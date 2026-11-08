# Vault Agent for users-service. VAULT_ADDR and VAULT_CACERT come from the
# environment. Files land in the volume users-secrets, mounted read-only in
# users-service:
#   /run/secrets/config/*   read through Spring Config Tree (application.yml)
#   /run/secrets/jwt-private.pem, /run/secrets/jwks/dev.pem   read by FileSystemSigningKeyProvider
#
# A secret that was never seeded renders an empty file, and the Agent healthcheck
# (test -s) then keeps it unhealthy, so the consumer does not start. error_on_missing_key
# also fails the render when a secret exists but a field is missing.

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
  contents             = "{{ with secret \"secret/data/tpi/identity/db\" }}{{ .Data.data.app_password }}{{ end }}"
  destination          = "/run/secrets/config/db-password"
  perms                = "0444"
  error_on_missing_key = true
}

template {
  contents             = "{{ with secret \"secret/data/tpi/identity/bootstrap\" }}{{ .Data.data.password }}{{ end }}"
  destination          = "/run/secrets/config/admin-bootstrap-password"
  perms                = "0444"
  error_on_missing_key = true
}

template {
  contents             = "{{ with secret \"secret/data/tpi/identity/jwt\" }}{{ .Data.data.private_key }}{{ end }}"
  destination          = "/run/secrets/jwt-private.pem"
  perms                = "0444"
  error_on_missing_key = true
}

# The file name is the kid (JWT_ACTIVE_KID, default "dev"). Rotating the kid
# means changing this destination and JWT_ACTIVE_KID together.
template {
  contents             = "{{ with secret \"secret/data/tpi/identity/jwt\" }}{{ .Data.data.public_key }}{{ end }}"
  destination          = "/run/secrets/jwks/dev.pem"
  perms                = "0444"
  error_on_missing_key = true
}

# Garage credential for the users-avatars bucket (docs/storage.md). Not in the healthcheck on
# purpose: until it is seeded, these render empty (same as every other secret here, L7) and
# users-service treats a blank value as missing, so it answers 503 on the avatar endpoints
# instead of failing to start — the Agent keeps retrying, the rest still renders.
template {
  contents             = "{{ with secret \"secret/data/tpi/identity/storage-users\" }}{{ .Data.data.access_key }}{{ end }}"
  destination          = "/run/secrets/config/s3-access-key"
  perms                = "0444"
  error_on_missing_key = true
}

template {
  contents             = "{{ with secret \"secret/data/tpi/identity/storage-users\" }}{{ .Data.data.secret_key }}{{ end }}"
  destination          = "/run/secrets/config/s3-secret-key"
  perms                = "0444"
  error_on_missing_key = true
}

# Key that encrypts the TOTP secrets of users-service. Not in the healthcheck on purpose, like the
# Garage credential: a users image that does not know TOTP keeps starting while this is unseeded.
# An image that does know it refuses to start on a blank key, with a message that names the property.
# Never rotate it once users have TOTP: every stored secret and recovery code stops matching.
template {
  contents             = "{{ with secret \"secret/data/tpi/identity/totp\" }}{{ .Data.data.encryption_key }}{{ end }}"
  destination          = "/run/secrets/config/totp-encryption-key"
  perms                = "0444"
  error_on_missing_key = true
}

# Privacy keys of users-service: PRIVACY_SEAL_KEY seals the identity of an erased account and
# PRIVACY_LEGAJO_PEPPER keys the HMAC of a retired student number. Both are irreversible, so unlike the
# Garage credential they ARE in the Agent healthcheck: an unseeded record renders empty files and the
# Agent stays unhealthy, so users-service never starts with a blank key. Run
# scripts/vault-seed-identity.sh BEFORE redeploying this Agent (docs/vault.md).
# Two files because Spring Config Tree takes one property per file. Both read the same record, which
# the seed writes in a single put and which is never rotated, so they cannot come from different versions.
# Never rotate either: sealed identities and retired-legajo checks stop matching.
template {
  contents             = "{{ with secret \"secret/data/tpi/identity/privacy\" }}{{ .Data.data.seal_key }}{{ end }}"
  destination          = "/run/secrets/config/privacy-seal-key"
  perms                = "0444"
  error_on_missing_key = true
}

template {
  contents             = "{{ with secret \"secret/data/tpi/identity/privacy\" }}{{ .Data.data.legajo_pepper }}{{ end }}"
  destination          = "/run/secrets/config/privacy-legajo-pepper"
  perms                = "0444"
  error_on_missing_key = true
}
