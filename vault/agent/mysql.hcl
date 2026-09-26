# Vault Agent for the mysql container. The official image reads password files,
# so neither the root nor application credential appears in the environment.

auto_auth {
  method "approle" {
    config = {
      role_id_file_path                   = "/vault/auth/role_id"
      secret_id_file_path                 = "/vault/auth/secret_id"
      remove_secret_id_file_after_reading = false
    }
  }
}

template {
  contents             = "{{ with secret \"secret/data/tpi/identity/db\" }}{{ .Data.data.root_password }}{{ end }}"
  destination          = "/run/secrets/root-password"
  perms                = "0444"
  error_on_missing_key = true
}

template {
  contents             = "{{ with secret \"secret/data/tpi/identity/db\" }}{{ .Data.data.app_password }}{{ end }}"
  destination          = "/run/secrets/app-password"
  perms                = "0444"
  error_on_missing_key = true
}
