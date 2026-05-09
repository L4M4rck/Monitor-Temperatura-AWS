#!/bin/bash
# provision_lb.sh — Instala HAProxy + Keepalived
# Uso: provision_lb.sh [master|backup] [self_ip] [peer_ip]
set -e

ROLE=$1       # master | backup
SELF_IP=$2    # IP de este LB
PEER_IP=$3    # IP del otro LB

echo "========================================"
echo " Configurando LB ($ROLE) — $SELF_IP"
echo "========================================"

apt-get update -y
apt-get install -y haproxy keepalived

# ── HAProxy ───────────────────────────────────────────────────────────────────
cat > /etc/haproxy/haproxy.cfg << 'EOF'
global
    log /dev/log local0
    daemon
    maxconn 256

defaults
    mode    http
    log     global
    option  httplog
    option  dontlognull
    timeout connect 5s
    timeout client  30s
    timeout server  30s

frontend sensor_front
    bind *:80
    default_backend sensor_back

backend sensor_back
    balance     roundrobin
    option      httpchk GET /api/status
    http-check  expect status 200
    server      vm-a 192.168.56.20:5000 check inter 3s fall 3 rise 2
    server      vm-b 192.168.56.21:5000 check inter 3s fall 3 rise 2

listen haproxy_stats
    bind *:8404
    stats enable
    stats uri /stats
    stats refresh 10s
    stats show-node
EOF

systemctl enable haproxy
systemctl restart haproxy

# ── Keepalived ────────────────────────────────────────────────────────────────
# Detectar la interfaz de la red privada (la que no es lo ni enp0s3/eth0)
IFACE=$(ip -o link show | awk -F': ' '{print $2}' | grep -v '^lo$' | grep -v '^enp0s3$' | grep -v '^eth0$' | head -1)
echo "Interfaz privada detectada: $IFACE"

if [ "$ROLE" = "master" ]; then
  STATE="MASTER"
  PRIORITY=100
else
  STATE="BACKUP"
  PRIORITY=90
fi

cat > /etc/keepalived/keepalived.conf << EOF
global_defs {
    router_id ${ROLE}_LB
}

vrrp_script chk_haproxy {
    script "systemctl is-active haproxy"
    interval 2
    weight   -20
}

vrrp_instance VI_1 {
    state               ${STATE}
    interface           ${IFACE}
    virtual_router_id   51
    priority            ${PRIORITY}
    advert_int          1
    authentication {
        auth_type PASS
        auth_pass sensor2024
    }
    virtual_ipaddress {
        192.168.56.100
    }
    track_script {
        chk_haproxy
    }
}
EOF

systemctl enable keepalived
systemctl restart keepalived

echo "========================================"
echo " LB ($ROLE) configurado:"
echo "   HAProxy stats : http://${SELF_IP}:8404/stats"
echo "   VIP            : 192.168.56.100"
echo "========================================"
