# Vault Agent for team __TEAM__ (rendered by scripts/vault-onboard-team.sh).
# VAULT_ADDR and VAULT_CACERT come from the environment. The AppRole credentials
# are two files, role_id and secret_id, in /vault/auth.
#
# Everything stored at secret/tpi/__TEAM__/env is rendered as KEY=value lines in
# /run/secrets/app.env, one line per key. Put launch parameters there (JAVA_TOOL_OPTIONS,
# a topic name) next to secrets: they are read the same way, not through a shell wrapper.
# The service client Identity issues for you (when your micro calls another one) is added
# to the same secret as APP_CLIENT_SECRET, so it reaches the app with no file to copy.
#
# The Agent ERRORS on a secret that does not exist (Vault docs: "the templating engine
# will always error if a secret is missing"), so scripts/vault-onboard-team.sh creates
# secret/tpi/__TEAM__/env before the first handover. Do not delete it. See docs/vault-teams.md.

auto_auth {
  method "approle" {
    config = {
      role_id_file_path                   = "/vault/auth/role_id"
      secret_id_file_path                 = "/vault/auth/secret_id"
      remove_secret_id_file_after_reading = false
    }
  }
}

# KV values are static secrets: poll them so a changed value reaches the file without
# restarting the Agent. The consumer still reads the file at launch (restart to pick it up).
template_config {
  static_secret_render_interval = "1m"
}

# Spring binds SPRING_DATASOURCE_PASSWORD to spring.datasource.password only when it is a process
# environment variable; in an imported properties file the key is taken literally. So a SPRING_* key
# is also written under its property name (lowercase, _ -> .), the name Spring looks up there.
template {
  contents    = <<EOT
# Rendered by the Vault Agent from secret/tpi/__TEAM__/env — change values in Vault, not here.
{{ with secret "secret/data/tpi/__TEAM__/env" }}{{ range $k, $v := .Data.data }}{{ $k }}={{ $v }}
{{ if regexMatch "^SPRING_" $k }}{{ $k | replaceAll "_" "." | toLower }}={{ $v }}
{{ end }}{{ end }}{{ end }}
EOT
  destination = "/run/secrets/app.env"
  perms       = "0444"
}
