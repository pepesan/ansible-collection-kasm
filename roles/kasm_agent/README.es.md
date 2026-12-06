# pepesan.kasm.kasm_agent

Instala Kasm Workspaces en un host como agente remoto y lo registra en un manager ya instalado. El rol invoca `pepesan.kasm.docker`; instala primero los roles de terceros con `ansible-galaxy role install -r requirements.yml`.

## Variables obligatorias

| Variable | Valor predeterminado | Descripción |
|---|---|---|
| `kasm_manager_hostname` | Sin definir | FQDN del manager; obligatorio. |
| `kasm_manager_token` | Se lee de `{{ kasm_credentials_dir }}/<fqdn-manager>-manager-token.pass` | Token de registro. Se recomienda el fichero de credenciales del nodo de control; los overrides se ocultan en los logs de Ansible. |

## Variables opcionales

| Variable | Valor predeterminado | Descripción |
|---|---|---|
| `kasm_version` | `1.19.0` | Versión de Kasm; debe coincidir con la del manager. |
| `kasm_dir` | `/opt/kasm` | Directorio del release y ficheros auxiliares. |
| `kasm_base_domain` | `example.com` | Sufijo de dominio para derivar el nombre público del agente. |
| `kasm_agent_public_hostname` | `inventory_hostname` si es FQDN; si no, `{{ node_name }}.{{ kasm_base_domain }}` | Nombre del agente registrado en Kasm. |
| `kasm_credentials_dir` | `$KASM_DATA_DIR/.credentials` o `{{ playbook_dir }}/data/.credentials` | Directorio de credenciales del nodo de control. |
| `kasm_agent_install_state` | `/opt/kasm/.pepesan_installer_state_agent` | Marcador de `fix_and_install_kasm.sh` (contenedores arriba). Separado del marcador del rol, que solo se escribe tras verificar el registro. |
| `kasm_agent_restrict_443_to_manager` | `false` | Descarta el TCP 443 entrante de cualquier dirección distinta del manager, en la interfaz pública, con una regla en `DOCKER-USER` (`/usr/local/sbin/kasm-restrict-443`). La IP del manager se resuelve desde el agente. `kasm-agent-443.service` reaplica la regla al arrancar Docker. No se usan UFW ni firewalld: sus reglas de INPUT no filtran el tráfico que publica Docker. Solo IPv4; hay que volver a ejecutar el rol si cambia la dirección del manager. |

El rol guarda `install.sh --help` en `{{ kasm_dir }}/install-help.txt` y lee el flag de EULA que anuncia ese instalador. Después instala el agente con [`fix_and_install_kasm.sh`](../kasm/files/fix_and_install_kasm.sh), el mismo script que usan los roles de manager y todo en uno. Ese script reintenta el instalador hasta tres veces, vuelve a habilitar los plugins de Docker que la carrera de arranque deja deshabilitados, y decide el éxito por los contenedores que deben estar en marcha (`kasm_agent` y `kasm_proxy`).

El instalador se ejecuta con `--ignore-dep-failures` (no espera el prompt «Would you like to continue (y/n)?» cuando falla una dependencia opcional, como v4l2loopback) y con `--no-swap-check` (no pregunta por crear una partición de swap). Sin ellos la ejecución esperaría para siempre en `/dev/tty`. El token de registro es un argumento del instalador, por eso la tarea de instalación lleva `no_log`.

Hay dos marcadores con significados distintos:

- `kasm_agent_install_state` (por defecto `/opt/kasm/.pepesan_installer_state_agent`): lo escribe `fix_and_install_kasm.sh` cuando los contenedores están arriba. El rol borra uno antiguo antes de instalar si el contenedor `kasm_agent` no está en marcha.
- `kasm_agent_marker` (por defecto `/opt/kasm/.pepesan_install_complete_agent`): solo se escribe después de que `agent_verify.sh` vea el agente sano y enviando heartbeats (`Finished heartbeat` en sus logs), sin errores de registro. Un registro fallido no deja marcador.

En ejecuciones posteriores el rol omite la instalación si existe `kasm_agent_marker`. Si el contenedor `kasm_agent` ya está en marcha pero falta el marcador, el rol solo verifica el registro y no reinstala.

La salida del instalador va a `/var/log/kasm-agent-install.log` (modo `0600`, solo root). La tarea de instalación tiene `no_log` para que el token nunca aparezca en la salida de Ansible. Si falla, el rol muestra las últimas líneas de ese log con el valor del token sustituido.

## Ejemplo

```yaml
- hosts: kasm_agents
  become: true
  roles:
    - role: pepesan.kasm.kasm_agent
      vars:
        kasm_manager_hostname: manager.example.com
```

El token se lee en el nodo de control; el fichero debe tener permisos `0600`. Un token incorrecto o un manager inaccesible hace fallar la ejecución y no crea `kasm_agent_marker`. El mensaje de fallo muestra las últimas líneas de `/var/log/kasm-agent-install.log` con el valor del token sustituido.

**Límite conocido:** si la primera ejecución instaló `kasm_agent` con un token erróneo, el contenedor sigue en marcha reintentando con ese token. Una ejecución posterior con el token bueno encuentra el contenedor en marcha y solo verifica, así que sigue fallando. Para recuperarlo, retirar el agente con [`kasm_uninstall`](../kasm_uninstall/README.es.md) (layout `agent`) y volver a ejecutar el rol. El desregistro del agente en el manager sigue siendo un paso manual en la UI de Kasm.
