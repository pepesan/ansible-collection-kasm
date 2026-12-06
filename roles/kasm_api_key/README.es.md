# kasm_api_key

**Nombre completo:** `pepesan.kasm.kasm_api_key` (colección [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Crea, o reutiliza, la API key persistente que usan los demás roles de la
colección para hablar con la API pública y de administración de Kasm. La key
vive en `{{ kasm_dir }}/.kasm_api_key.json` (modo `0600`) en el servidor de Kasm.

Es el único punto donde la colección escribe las filas de la key
(`api_configs`, `group_permissions`) en PostgreSQL. Crear una key no se puede
hacer por API, así que este paso sigue en SQL.

## Comportamiento

- **Sin fichero:** crea la key y sus dos filas, y escribe el fichero.
- **Fichero presente y respondiendo (HTTP 200):** lo reutiliza. No cambia nada.
- **Fichero presente, rechazado (HTTP 401):** la key ya no existe en Kasm (por
  ejemplo tras reinstalar conservando `kasm_dir`). Se regenera.
- **Cualquier otro caso** (HTTP 500, estado inesperado): el rol falla y no
  regenera la key. Los errores de conexión se reintentan durante hasta 5 minutos,
  porque la API puede estar arrancando.

Un bloqueo serializa las ejecuciones concurrentes. Tras el bootstrap el rol
vuelve a comprobar la key: la ejecución falla si no responde 200.

## Variables

| Variable | Por defecto | Propósito |
|---|---|---|
| `kasm_dir` | `/opt/kasm` | Directorio de instalación de Kasm; el fichero es `{{ kasm_dir }}/.kasm_api_key.json` |
| `kasm_url` | `https://127.0.0.1:443` | URL base de Kasm para la comprobación |
| `kasm_db_exec` | `docker exec kasm docker exec kasm_db` | Prefijo que llega a PostgreSQL. En un manager oficial usa `docker exec kasm_db` |

## Ejemplo

```yaml
- hosts: kasm
  roles:
    - pepesan.kasm.kasm_api_key
```

`kasm_workspace` ejecuta este rol antes de crear un workspace, así que los demás
roles solo necesitan que la key exista (la crea este rol o `kasm_workspace`).
