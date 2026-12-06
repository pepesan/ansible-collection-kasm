# kasm_user

**Fully qualified name:** `pepesan.kasm.kasm_user` (collection [`pepesan.kasm`](https://galaxy.ansible.com/ui/repo/published/pepesan/kasm/))

Creates or deletes a Kasm application user (e.g. `user@kasm.local`) via
`kasm_user_state: present|absent` — **not** the Linux `student` user (see
[`student`](../student/README.md)), a Kasm account inside the application
itself.

Kasm's public API handles everything: user creation and deletion
(`create_user`, `delete_user`), the group lookup (`get_groups`) and group
membership (`add_user_group`). The role does not touch the database. A user
created through the API is only in `All Users`; the group named in
`kasm_user_group_name` is added explicitly.

## Requires an existing API key

Reuses the persistent, ansible-managed API key bootstrapped by
[`kasm_workspace`](../kasm_workspace/README.md) (`{{ kasm_dir }}/.kasm_api_key.json`)
rather than minting its own. Run `kasm_workspace` at least once first; its key
successfully supported user listing, creation, and deletion against Kasm
1.19.0. If you create a key manually, grant it the **Users Create**, **Users
Delete**, and **Users View** permissions. The bootstrapped key is the admin key
(permission 100), so the group steps (`get_groups`, `add_user_group`) work with
it. The group steps with a restricted key were **not tested**: a manual key
needs more than the three permissions above for them, so check it on a server
before relying on `kasm_user_group_name`.

## Idempotency

Checks `get_users` first; `create_user` only runs if no user with that
username exists yet, `delete_user` only runs if one does.

With `kasm_user_group_name`, the group is resolved with `get_groups` **before**
anything is created: a name that matches no group, or more than one, fails the
run and leaves no user behind. After create/delete the role reads `get_users`
again, and calls `add_user_group` only when the user is not yet a member. Kasm
answers 400 to adding an existing member or removing a non-member, so the role
never sends those. A final read checks the membership.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `kasm_user_username` | — (required) | e.g. `user@kasm.local` |
| `kasm_user_state` | `present` | `present` creates if missing; `absent` deletes if present |
| `kasm_user_password` | random (20 chars), persisted per host and user | Password of the Kasm user being created. Pass it with `-e` to set a fixed one |
| `kasm_user_credentials_dir` | `<current directory>/.credentials` | Where the generated password lives: `<dir>/<host>-kasm-user-<username>.pass` (mode 600) |
| `kasm_user_first_name` / `_last_name` / `_organization` / `_phone` | `""` | Optional profile fields |
| `kasm_user_locked` / `_disabled` | `false` | Account flags |
| `kasm_url` | `https://127.0.0.1:443` | Kasm base URL |
| `kasm_user_api_key_file` | `{{ kasm_dir }}/.kasm_api_key.json` | Where to read the API key from |
| `kasm_user_group_name` | `""` | Optional group to join for `present`. It must exist and match its name exactly once (the role fails otherwise). Empty leaves membership unchanged |

## Example


Create a Kasm user. The password is random by default (20 characters) and saved in
`.credentials/<host>-kasm-user-<username>.pass` on your machine:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_user
      vars:
        kasm_user_username: "alice@example.com"
        kasm_user_first_name: "Alice"
        kasm_user_last_name: "Smith"
```

With a password of your own, kept in an Ansible Vault file:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_user
      vars:
        kasm_user_username: "alice@example.com"
        kasm_user_password: "{{ vault_alice_password }}"
```

Delete a user:

```yaml
- hosts: kasm
  roles:
    - role: pepesan.kasm.kasm_user
      vars:
        kasm_user_username: "alice@example.com"
        kasm_user_state: absent
```

It needs the persistent API key that registering the first workspace creates (see
[`kasm_workspace`](../kasm_workspace/README.md)). This password is a different variable from the built-in
`user@kasm.local`'s (`kasm_default_user_password`, see [`kasm_credentials`](../kasm_credentials/README.md)).
