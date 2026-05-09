#!/bin/bash
# cleanup.sh — Elimina TODOS los recursos AWS del proyecto
# ⚠️  IRREVERSIBLE. Esto borra instancias, base de datos y red.

STATE_FILE="aws-resources.env"
if [ ! -f "$STATE_FILE" ]; then
  echo "❌ No se encontró $STATE_FILE."
  exit 1
fi
source $STATE_FILE

echo "=============================================="
echo " ⚠️  ELIMINANDO recursos AWS del proyecto: $PROJECT"
echo " Región: $REGION"
echo "=============================================="
read -p " ¿Estás seguro? Escribe 'si' para continuar: " CONFIRM
if [ "$CONFIRM" != "si" ]; then echo "Cancelado."; exit 0; fi

echo "[1] Eliminando ALB y Target Group..."
aws elbv2 delete-load-balancer --load-balancer-arn $ALB_ARN 2>/dev/null || true
sleep 5
aws elbv2 delete-target-group --target-group-arn $TG_ARN 2>/dev/null || true

echo "[2] Terminando instancias EC2..."
aws ec2 terminate-instances --instance-ids $EC2_1 $EC2_2 2>/dev/null || true
aws ec2 wait instance-terminated --instance-ids $EC2_1 $EC2_2 2>/dev/null || true

echo "[3] Eliminando RDS..."
aws rds delete-db-instance \
  --db-instance-identifier $RDS_IDENTIFIER \
  --skip-final-snapshot 2>/dev/null || true
echo "  Esperando eliminación de RDS (~5 min)..."
aws rds wait db-instance-deleted \
  --db-instance-identifier $RDS_IDENTIFIER 2>/dev/null || true
aws rds delete-db-subnet-group \
  --db-subnet-group-name ${PROJECT}-db-subnet-group 2>/dev/null || true

echo "[4] Vaciando y eliminando S3..."
aws s3 rm s3://${BUCKET} --recursive 2>/dev/null || true
aws s3 rb s3://${BUCKET} 2>/dev/null || true

echo "[5] Eliminando Key Pair..."
aws ec2 delete-key-pair --key-name $KEY_NAME 2>/dev/null || true

echo "[6] Eliminando Security Groups..."
aws ec2 delete-security-group --group-id $EC2_SG 2>/dev/null || true
aws ec2 delete-security-group --group-id $RDS_SG 2>/dev/null || true
aws ec2 delete-security-group --group-id $ALB_SG 2>/dev/null || true

echo "[7] Eliminando subnets, route table e IGW..."
aws ec2 disassociate-route-table \
  --association-id $(aws ec2 describe-route-tables \
    --route-table-ids $RTB_PUB \
    --query 'RouteTables[0].Associations[0].RouteTableAssociationId' \
    --output text 2>/dev/null) 2>/dev/null || true
aws ec2 delete-route-table --route-table-id $RTB_PUB 2>/dev/null || true
aws ec2 detach-internet-gateway --internet-gateway-id $IGW_ID --vpc-id $VPC_ID 2>/dev/null || true
aws ec2 delete-internet-gateway --internet-gateway-id $IGW_ID 2>/dev/null || true
for SN in $SUBNET_PUB1 $SUBNET_PUB2 $SUBNET_PRV1 $SUBNET_PRV2; do
  aws ec2 delete-subnet --subnet-id $SN 2>/dev/null || true
done
aws ec2 delete-vpc --vpc-id $VPC_ID 2>/dev/null || true

echo "[8] Eliminando IAM Role..."
aws iam remove-role-from-instance-profile \
  --instance-profile-name ${PROJECT}-ec2-profile \
  --role-name ${PROJECT}-ec2-role 2>/dev/null || true
aws iam delete-instance-profile \
  --instance-profile-name ${PROJECT}-ec2-profile 2>/dev/null || true
aws iam detach-role-policy \
  --role-name ${PROJECT}-ec2-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess 2>/dev/null || true
aws iam delete-role --role-name ${PROJECT}-ec2-role 2>/dev/null || true

echo ""
echo "=============================================="
echo " ✅ Cleanup completo. Todos los recursos eliminados."
echo "=============================================="
rm -f $STATE_FILE
