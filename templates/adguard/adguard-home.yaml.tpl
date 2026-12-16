# /opt/AdGuardHome/AdGuardHome.yaml — Configuracion inicial nativa (sin Docker)
# Panel administrativo y DNS restringidos exclusivamente a la interfaz WireGuard.
http:
  pprof:
    port: 6060
    enabled: false
  address: __WG_SERVER_IPV4__:__ADGUARD_PANEL_PORT__
  session_ttl: 720h
users: []
auth_attempts: 5
block_auth_min: 15
http_proxy: ""
language: es
theme: auto
dns:
  bind_hosts:
    - __WG_SERVER_IPV4__
__ADGUARD_IPV6_BIND__
  port: 53
  anonymize_client_ip: false
  ratelimit: 30
  ratelimit_subnet_len_ipv4: 24
  ratelimit_subnet_len_ipv6: 56
  refuse_any: true
  upstream_dns:
    - 127.0.0.1:__UNBOUND_UPSTREAM_PORT__
  upstream_dns_file: ""
  bootstrap_dns:
    - 127.0.0.1:__UNBOUND_UPSTREAM_PORT__
  fallback_dns: []
  all_servers: false
  fastest_addr: false
  cache_size: 4194304
  cache_ttl_min: 0
  cache_ttl_max: 0
  cache_optimistic: false
  enable_dnssec: false
  edns_client_subnet:
    enabled: false
  max_goroutines: 300
  handle_ddr: false
tls:
  enabled: false
querylog:
  enabled: true
  file_enabled: true
  interval: 24h
  size_memory: 1000
statistics:
  enabled: true
  interval: 24h
filters:
  - enabled: true
    url: https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt
    name: AdGuard DNS filter
    id: 1
  - enabled: true
    url: https://adguardteam.github.io/HostlistsRegistry/assets/filter_2.txt
    name: AdAway Default Blocklist
    id: 2
filtering:
  blocking_mode: default
  protection_enabled: true
  filtering_enabled: true
  rewrites:
    - domain: vpn.internal
      answer: __WG_SERVER_IPV4__
schema_version: 29
