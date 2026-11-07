# users-service: database password, JWT signing keys, initial admin password, Garage credential,
# TOTP encryption key, privacy keys.

path "secret/data/tpi/identity/db"            { capabilities = ["read"] }
path "secret/data/tpi/identity/jwt"           { capabilities = ["read"] }
path "secret/data/tpi/identity/bootstrap"     { capabilities = ["read"] }
path "secret/data/tpi/identity/storage-users" { capabilities = ["read"] }
path "secret/data/tpi/identity/totp"          { capabilities = ["read"] }
path "secret/data/tpi/identity/privacy"       { capabilities = ["read"] }
