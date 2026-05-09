#!/bin/bash
# verify.sh — Verifica que toda la infraestructura AWS está funcionando
set -e

STATE_FILE="aws-resources.env"
if [ ! -f "$STATE_FILE" ]; then
  echo "❌ No se encontró $STATE_FILE. Ejecuta deploy.sh primero."
  exit 1
fi
source $STATE_FILE

echo "=============================================="
echo " Verificando infraestructura AWS"
echo "=============================================="

PASS=0; FAIL=0

check() {
  local label=$1; local cmd=$2; local expected=$3
  result=$(eval "$cmd" 2>/dev/null || echo "ERROR")
  if echo "$result" | grep -qi "$expected"; then
    echo "  ✅ $label"
    PASS=$((PASS+1))
  else
    echo "  ❌ $label → $result"
    FAIL=$((FAIL+1))
  fi
}

echo ""
echo "── EC2 Instances ──────────────────────────────"
check "EC2-1 running" \
  "aws ec2 describe-instances --instance-ids $EC2_1 --query 'Reservations[0].Instances[0].State.Name' --output text" \
  "running"
check "EC2-2 running" \
  "aws ec2 describe-instances --instance-ids $EC2_2 --query 'Reservations[0].Instances[0].State.Name' --output text" \
  "running"

echo ""
echo "── RDS ────────────────────────────────────────"
check "RDS available" \
  "aws rds describe-db-instances --db-instance-identifier $RDS_IDENTIFIER --query 'DBInstances[0].DBInstanceStatus' --output text" \
  "available"

echo ""
echo "── ALB ────────────────────────────────────────"
check "ALB active" \
  "aws elbv2 describe-load-balancers --load-balancer-arns $ALB_ARN --query 'LoadBalancers[0].State.Code' --output text" \
  "active"

echo ""
echo "── Flask API (directo a EC2) ──────────────────"
check "EC2-1 API /api/status" \
  "curl -s --max-time 10 http://${EC2_1_IP}:5000/api/status" \
  "ok"
check "EC2-2 API /api/status" \
  "curl -s --max-time 10 http://${EC2_2_IP}:5000/api/status" \
  "ok"

echo ""
echo "── ALB Target Health ──────────────────────────"
TG_HEALTH=$(aws elbv2 describe-target-health \
  --target-group-arn $TG_ARN \
  --query 'TargetHealthDescriptions[*].[Target.Id,TargetHealth.State]' \
  --output table 2>/dev/null)
echo "$TG_HEALTH"

echo ""
echo "── Dashboard via ALB ──────────────────────────"
check "Dashboard HTTP 200" \
  "curl -s -o /dev/null -w '%{http_code}' --max-time 15 http://${ALB_DNS}" \
  "200"

echo ""
echo "── Datos en RDS ───────────────────────────────"
TOTAL=$(curl -s --max-time 10 http://${EC2_1_IP}:5000/api/status 2>/dev/null | grep -o '"total_readings":[0-9]*' | cut -d: -f2 || echo "?")
echo "  📊 Registros en BD: $TOTAL"

echo ""
echo "=============================================="
echo " Resultado: $PASS ✅ pasaron | $FAIL ❌ fallaron"
echo "=============================================="
echo " 🌐 Dashboard: http://${ALB_DNS}"
echo " 🔑 SSH EC2-1: ssh -i ${KEY_NAME}.pem ubuntu@${EC2_1_IP}"
echo " 🔑 SSH EC2-2: ssh -i ${KEY_NAME}.pem ubuntu@${EC2_2_IP}"
echo ""
echo " Logs Docker EC2-1:"
echo "   ssh -i ${KEY_NAME}.pem ubuntu@${EC2_1_IP} 'cd /home/ubuntu/app && docker compose logs --tail=20'"
