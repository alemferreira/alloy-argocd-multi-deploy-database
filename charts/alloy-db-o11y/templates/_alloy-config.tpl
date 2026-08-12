{{/*
Generate Alloy River config for a list of databases (shard).
Expects dict: databases (list), Values
*/}}
{{- define "alloy-db-o11y.alloyConfig" -}}
{{- $dbs := .databases }}
// Auto-generated Alloy config for Database Observability shard
// Do not edit by hand — rendered by the alloy-db-o11y Helm chart.

prometheus.remote_write "metrics_service" {
  endpoint {
    url = sys.env("GCLOUD_HOSTED_METRICS_URL")

    basic_auth {
      username = sys.env("GCLOUD_HOSTED_METRICS_ID")
      password = sys.env("GCLOUD_METRICS_API_KEY")
    }
  }
}

loki.write "logs_service" {
  endpoint {
    url = sys.env("GCLOUD_HOSTED_LOGS_URL")

    basic_auth {
      username = sys.env("GCLOUD_HOSTED_LOGS_ID")
      password = sys.env("GCLOUD_LOGS_API_KEY")
    }
  }
}

{{- range $db := $dbs }}
{{- $comp := include "alloy-db-o11y.componentName" $db.name }}
{{- if eq $db.engine "mysql" }}

// ----- MySQL: {{ $db.name }} -----
local.file "mysql_secret_{{ $comp }}" {
  filename  = "/var/lib/alloy/dsn/mysql_secret_{{ $comp }}"
  is_secret = true
}

prometheus.exporter.mysql "mysql_{{ $comp }}" {
  data_source_name  = local.file.mysql_secret_{{ $comp }}.content
  enable_collectors = ["perf_schema.eventsstatements"]

  perf_schema.eventsstatements {
    limit      = 100
    text_limit = 0
  }
}

database_observability.mysql "mysql_{{ $comp }}" {
  data_source_name = local.file.mysql_secret_{{ $comp }}.content
  forward_to       = [loki.relabel.database_observability_mysql_{{ $comp }}.receiver]
  targets          = prometheus.exporter.mysql.mysql_{{ $comp }}.targets

  allow_update_performance_schema_settings = true

  query_samples {
    auto_enable_setup_consumers = true
  }

  setup_actors {
    auto_update_setup_actors = true
  }
}

loki.relabel "database_observability_mysql_{{ $comp }}" {
  forward_to = [loki.write.logs_service.receiver]

  rule {
    target_label = "instance"
    replacement  = "{{ $db.name }}"
  }

  rule {
    target_label = "job"
    replacement  = "integrations/db-o11y"
  }
}

discovery.relabel "database_observability_mysql_{{ $comp }}" {
  targets = database_observability.mysql.mysql_{{ $comp }}.targets

  rule {
    target_label = "job"
    replacement  = "integrations/db-o11y"
  }

  rule {
    source_labels = ["instance"]
    target_label  = "dsn"
  }

  rule {
    target_label = "instance"
    replacement  = "{{ $db.name }}"
  }
}

prometheus.scrape "database_observability_mysql_{{ $comp }}" {
  targets    = discovery.relabel.database_observability_mysql_{{ $comp }}.output
  forward_to = [prometheus.remote_write.metrics_service.receiver]
}
{{- else if eq $db.engine "postgres" }}

// ----- PostgreSQL: {{ $db.name }} -----
local.file "postgres_secret_{{ $comp }}" {
  filename  = "/var/lib/alloy/dsn/postgres_secret_{{ $comp }}"
  is_secret = true
}

prometheus.exporter.postgres "postgres_{{ $comp }}" {
  data_source_names  = [local.file.postgres_secret_{{ $comp }}.content]
  enabled_collectors = ["stat_statements"]

  stat_statements {
    exclude_users = ["db-o11y"]
  }

  autodiscovery {
    enabled = true
  }
}

database_observability.postgres "postgres_{{ $comp }}" {
  data_source_name  = local.file.postgres_secret_{{ $comp }}.content
  forward_to        = [loki.relabel.database_observability_postgres_{{ $comp }}.receiver]
  targets           = prometheus.exporter.postgres.postgres_{{ $comp }}.targets
  enable_collectors = ["query_details", "query_samples", "schema_details", "explain_plans"]
  exclude_users     = ["db-o11y"]
}

loki.relabel "database_observability_postgres_{{ $comp }}" {
  forward_to = [loki.write.logs_service.receiver]

  rule {
    target_label = "instance"
    replacement  = "{{ $db.name }}"
  }

  rule {
    target_label = "job"
    replacement  = "integrations/db-o11y"
  }
}

discovery.relabel "database_observability_postgres_{{ $comp }}" {
  targets = database_observability.postgres.postgres_{{ $comp }}.targets

  rule {
    target_label = "job"
    replacement  = "integrations/db-o11y"
  }

  rule {
    source_labels = ["instance"]
    target_label  = "dsn"
  }

  rule {
    target_label = "instance"
    replacement  = "{{ $db.name }}"
  }
}

prometheus.scrape "database_observability_postgres_{{ $comp }}" {
  targets    = discovery.relabel.database_observability_postgres_{{ $comp }}.output
  forward_to = [prometheus.remote_write.metrics_service.receiver]
}
{{- else }}
{{- fail (printf "unsupported engine %q for database %s" $db.engine $db.name) }}
{{- end }}
{{- end }}
{{- end }}
