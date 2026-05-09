#!/bin/bash
# deploy.sh — Crea toda la infraestructura AWS para el Sensor Dashboard
# Arquitectura: VPC → 2 subnets públicas + 2 privadas → ALB → 2 EC2 (Docker) → RDS MySQL
#
# Uso: bash deploy.sh
# Prerequisito: aws configure ya ejecutado con credenciales válidas

set -e

# ─── Variables ────────────────────────────────────────────────────────────────
REGION="us-east-1"
PROJECT="sensor-iot"
DB_MASTER_USER="admin"
DB_MASTER_PASS="SensorAdmin2024!"   # Contraseña del master de RDS
DB_APP_USER="sensoruser"
DB_APP_PASS="sensorpass123"
DB_NAME="sensordb"
INSTANCE_TYPE="t3.micro"
STATE_FILE="aws-resources.env"

echo "=============================================="
echo " Desplegando Sensor Dashboard en AWS"
echo " Región: $REGION | Proyecto: $PROJECT"
echo "=============================================="

# ─── 1. VPC ───────────────────────────────────────────────────────────────────
echo "[1/14] Creando VPC..."
VPC_ID=$(aws ec2 create-vpc \
  --cidr-block 10.0.0.0/16 \
  --region $REGION \
  --query 'Vpc.VpcId' --output text)
aws ec2 modify-vpc-attribute --vpc-id $VPC_ID --enable-dns-hostnames
aws ec2 create-tags --resources $VPC_ID --tags Key=Name,Value=${PROJECT}-vpc Key=Project,Value=$PROJECT
echo "  VPC: $VPC_ID"

# ─── 2. Subnets ───────────────────────────────────────────────────────────────
echo "[2/14] Creando subnets..."

# Públicas (EC2 + ALB)
SUBNET_PUB1=$(aws ec2 create-subnet \
  --vpc-id $VPC_ID --cidr-block 10.0.1.0/24 \
  --availability-zone ${REGION}a \
  --query 'Subnet.SubnetId' --output text)
aws ec2 create-tags --resources $SUBNET_PUB1 --tags Key=Name,Value=${PROJECT}-pub-1a

SUBNET_PUB2=$(aws ec2 create-subnet \
  --vpc-id $VPC_ID --cidr-block 10.0.2.0/24 \
  --availability-zone ${REGION}b \
  --query 'Subnet.SubnetId' --output text)
aws ec2 create-tags --resources $SUBNET_PUB2 --tags Key=Name,Value=${PROJECT}-pub-1b

# Privadas (RDS — requiere 2 AZs para el subnet group)
SUBNET_PRV1=$(aws ec2 create-subnet \
  --vpc-id $VPC_ID --cidr-block 10.0.3.0/24 \
  --availability-zone ${REGION}a \
  --query 'Subnet.SubnetId' --output text)
aws ec2 create-tags --resources $SUBNET_PRV1 --tags Key=Name,Value=${PROJECT}-prv-1a

SUBNET_PRV2=$(aws ec2 create-subnet \
  --vpc-id $VPC_ID --cidr-block 10.0.4.0/24 \
  --availability-zone ${REGION}b \
  --query 'Subnet.SubnetId' --output text)
aws ec2 create-tags --resources $SUBNET_PRV2 --tags Key=Name,Value=${PROJECT}-prv-1b

# Habilitar IP pública automática en subnets públicas
aws ec2 modify-subnet-attribute --subnet-id $SUBNET_PUB1 --map-public-ip-on-launch
aws ec2 modify-subnet-attribute --subnet-id $SUBNET_PUB2 --map-public-ip-on-launch
echo "  Subnets: pub=$SUBNET_PUB1, $SUBNET_PUB2 | prv=$SUBNET_PRV1, $SUBNET_PRV2"

# ─── 3. Internet Gateway ──────────────────────────────────────────────────────
echo "[3/14] Creando Internet Gateway..."
IGW_ID=$(aws ec2 create-internet-gateway \
  --query 'InternetGateway.InternetGatewayId' --output text)
aws ec2 attach-internet-gateway --internet-gateway-id $IGW_ID --vpc-id $VPC_ID
aws ec2 create-tags --resources $IGW_ID --tags Key=Name,Value=${PROJECT}-igw
echo "  IGW: $IGW_ID"

# ─── 4. Route Table pública ───────────────────────────────────────────────────
echo "[4/14] Configurando rutas..."
RTB_PUB=$(aws ec2 create-route-table \
  --vpc-id $VPC_ID --query 'RouteTable.RouteTableId' --output text)
aws ec2 create-route --route-table-id $RTB_PUB \
  --destination-cidr-block 0.0.0.0/0 --gateway-id $IGW_ID
aws ec2 associate-route-table --route-table-id $RTB_PUB --subnet-id $SUBNET_PUB1
aws ec2 associate-route-table --route-table-id $RTB_PUB --subnet-id $SUBNET_PUB2
aws ec2 create-tags --resources $RTB_PUB --tags Key=Name,Value=${PROJECT}-rtb-pub

# ─── 5. Security Groups ───────────────────────────────────────────────────────
echo "[5/14] Creando Security Groups..."

# ALB: acepta HTTP desde internet
ALB_SG=$(aws ec2 create-security-group \
  --group-name ${PROJECT}-alb-sg \
  --description "ALB - HTTP desde internet" \
  --vpc-id $VPC_ID --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress \
  --group-id $ALB_SG --protocol tcp --port 80 --cidr 0.0.0.0/0
aws ec2 create-tags --resources $ALB_SG --tags Key=Name,Value=${PROJECT}-alb-sg

# EC2: acepta tráfico del ALB en :5000 y SSH desde cualquier lado
EC2_SG=$(aws ec2 create-security-group \
  --group-name ${PROJECT}-ec2-sg \
  --description "EC2 - Flask desde ALB + SSH" \
  --vpc-id $VPC_ID --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress \
  --group-id $EC2_SG --protocol tcp --port 5000 --source-group $ALB_SG
aws ec2 authorize-security-group-ingress \
  --group-id $EC2_SG --protocol tcp --port 22 --cidr 0.0.0.0/0
aws ec2 create-tags --resources $EC2_SG --tags Key=Name,Value=${PROJECT}-ec2-sg

# RDS: acepta MySQL solo desde EC2
RDS_SG=$(aws ec2 create-security-group \
  --group-name ${PROJECT}-rds-sg \
  --description "RDS MySQL - solo desde EC2" \
  --vpc-id $VPC_ID --query 'GroupId' --output text)
aws ec2 authorize-security-group-ingress \
  --group-id $RDS_SG --protocol tcp --port 3306 --source-group $EC2_SG
aws ec2 create-tags --resources $RDS_SG --tags Key=Name,Value=${PROJECT}-rds-sg
echo "  SGs: ALB=$ALB_SG | EC2=$EC2_SG | RDS=$RDS_SG"

# ─── 6. Key Pair ──────────────────────────────────────────────────────────────
echo "[6/14] Creando Key Pair..."
KEY_NAME="${PROJECT}-key"
aws ec2 delete-key-pair --key-name $KEY_NAME 2>/dev/null || true
aws ec2 create-key-pair \
  --key-name $KEY_NAME \
  --query 'KeyMaterial' --output text > ${KEY_NAME}.pem
chmod 400 ${KEY_NAME}.pem
echo "  Key guardada: ${KEY_NAME}.pem"

# ─── 7. IAM Role para EC2 (acceso a S3) ──────────────────────────────────────
echo "[7/14] Creando IAM Role para EC2..."
TRUST_POLICY='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
aws iam create-role \
  --role-name ${PROJECT}-ec2-role \
  --assume-role-policy-document "$TRUST_POLICY" 2>/dev/null || true
aws iam attach-role-policy \
  --role-name ${PROJECT}-ec2-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess 2>/dev/null || true
aws iam create-instance-profile \
  --instance-profile-name ${PROJECT}-ec2-profile 2>/dev/null || true
aws iam add-role-to-instance-profile \
  --instance-profile-name ${PROJECT}-ec2-profile \
  --role-name ${PROJECT}-ec2-role 2>/dev/null || true
sleep 10   # IAM necesita unos segundos para propagar

# ─── 8. S3 Bucket + subida de la app ─────────────────────────────────────────
echo "[8/14] Subiendo app a S3..."
BUCKET="${PROJECT}-app-$(date +%s)"
aws s3 mb s3://${BUCKET} --region $REGION
aws s3 sync ../app s3://${BUCKET}/app/ \
  --exclude "*.pyc" --exclude "__pycache__/*" --exclude "*.csv" --exclude "venv/*"
echo "  Bucket: s3://$BUCKET"

# ─── 9. RDS Subnet Group ──────────────────────────────────────────────────────
echo "[9/14] Creando RDS Subnet Group..."
aws rds create-db-subnet-group \
  --db-subnet-group-name ${PROJECT}-db-subnet-group \
  --db-subnet-group-description "Sensor DB - subnets privadas" \
  --subnet-ids $SUBNET_PRV1 $SUBNET_PRV2

# ─── 10. RDS MySQL ────────────────────────────────────────────────────────────
echo "[10/14] Creando RDS MySQL (esto tarda ~10 minutos)..."
RDS_IDENTIFIER="${PROJECT}-mysql"
aws rds create-db-instance \
  --db-instance-identifier $RDS_IDENTIFIER \
  --db-instance-class db.t3.micro \
  --engine mysql \
  --engine-version "8.0" \
  --master-username $DB_MASTER_USER \
  --master-user-password $DB_MASTER_PASS \
  --db-name $DB_NAME \
  --allocated-storage 20 \
  --storage-type gp2 \
  --vpc-security-group-ids $RDS_SG \
  --db-subnet-group-name ${PROJECT}-db-subnet-group \
  --backup-retention-period 0 \
  --no-multi-az \
  --no-publicly-accessible \
  --tags Key=Name,Value=${PROJECT}-mysql Key=Project,Value=$PROJECT

echo "  RDS creándose... esperando disponibilidad (puede tomar 8-12 min)..."
aws rds wait db-instance-available --db-instance-identifier $RDS_IDENTIFIER
RDS_ENDPOINT=$(aws rds describe-db-instances \
  --db-instance-identifier $RDS_IDENTIFIER \
  --query 'DBInstances[0].Endpoint.Address' --output text)
echo "  RDS Endpoint: $RDS_ENDPOINT"

# ─── 11. AMI Ubuntu 22.04 ────────────────────────────────────────────────────
echo "[11/14] Obteniendo AMI Ubuntu 22.04..."
AMI_ID=$(aws ec2 describe-images \
  --owners 099720109477 \
  --filters "Name=name,Values=ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*" \
            "Name=state,Values=available" \
  --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
  --region $REGION --output text)
echo "  AMI: $AMI_ID"

# ─── 12. User Data para EC2 ───────────────────────────────────────────────────
# EC2-1: polling activo (recolecta datos del ESP32)
# EC2-2: solo lectura (sirve el dashboard, lee de RDS compartida)
# NOTA: Si el ESP32 no es accesible desde internet, ambas tienen ENABLE_POLLING=false
#       y los datos se cargan desde la migración local con migrate_db.sh

USER_DATA_1=$(cat <<EOF
#!/bin/bash
set -e
apt-get update -y
apt-get install -y ca-certificates curl gnupg
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu jammy stable" > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin default-mysql-client awscli curl

systemctl start docker
systemctl enable docker
usermod -aG docker ubuntu

# Esperar a que RDS esté disponible desde esta EC2
echo "Esperando conexión a RDS..."
until mysql -h ${RDS_ENDPOINT} -u ${DB_MASTER_USER} -p"${DB_MASTER_PASS}" --connect-timeout=5 -e "SELECT 1" 2>/dev/null; do
  sleep 10
done

# Crear usuario de la app en MySQL
mysql -h ${RDS_ENDPOINT} -u ${DB_MASTER_USER} -p"${DB_MASTER_PASS}" -e "
  CREATE USER IF NOT EXISTS '${DB_APP_USER}'@'%' IDENTIFIED WITH mysql_native_password BY '${DB_APP_PASS}';
  GRANT ALL PRIVILEGES ON ${DB_NAME}.* TO '${DB_APP_USER}'@'%';
  FLUSH PRIVILEGES;
"

# Descargar app desde S3
mkdir -p /home/ubuntu/app
aws s3 sync s3://${BUCKET}/app/ /home/ubuntu/app/

# .env para EC2-1
cat > /home/ubuntu/app/.env << 'ENVEOF'
DB_USER=${DB_APP_USER}
DB_PASSWORD=${DB_APP_PASS}
DB_HOST=${RDS_ENDPOINT}
DB_PORT=3306
DB_NAME=${DB_NAME}
ESP32_IP=192.168.1.26
DEVICE_ID=ESP32-EC2-1
LOCATION=Invernadero - AWS (EC2-1)
POLL_INTERVAL_SECONDS=10
ENABLE_POLLING=false
ENVEOF

chown -R ubuntu:ubuntu /home/ubuntu/app
cd /home/ubuntu/app
docker compose up -d --build
EOF
)

USER_DATA_2=$(cat <<EOF
#!/bin/bash
set -e
apt-get update -y
apt-get install -y ca-certificates curl gnupg
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu jammy stable" > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin awscli curl

systemctl start docker
systemctl enable docker
usermod -aG docker ubuntu

mkdir -p /home/ubuntu/app
aws s3 sync s3://${BUCKET}/app/ /home/ubuntu/app/

cat > /home/ubuntu/app/.env << 'ENVEOF'
DB_USER=${DB_APP_USER}
DB_PASSWORD=${DB_APP_PASS}
DB_HOST=${RDS_ENDPOINT}
DB_PORT=3306
DB_NAME=${DB_NAME}
ESP32_IP=192.168.1.26
DEVICE_ID=ESP32-EC2-2
LOCATION=Invernadero - AWS (EC2-2)
POLL_INTERVAL_SECONDS=0
ENABLE_POLLING=false
ENVEOF

chown -R ubuntu:ubuntu /home/ubuntu/app
cd /home/ubuntu/app

# EC2-2 espera que EC2-1 haya creado las tablas antes de arrancar
sleep 60
docker compose up -d --build
EOF
)

# ─── 13. Lanzar instancias EC2 ────────────────────────────────────────────────
echo "[12/14] Lanzando instancias EC2..."

INSTANCE_PROFILE_ARN=$(aws iam get-instance-profile \
  --instance-profile-name ${PROJECT}-ec2-profile \
  --query 'InstanceProfile.Arn' --output text)

EC2_1=$(aws ec2 run-instances \
  --image-id $AMI_ID \
  --instance-type $INSTANCE_TYPE \
  --key-name $KEY_NAME \
  --security-group-ids $EC2_SG \
  --subnet-id $SUBNET_PUB1 \
  --iam-instance-profile Arn=$INSTANCE_PROFILE_ARN \
  --user-data "$USER_DATA_1" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${PROJECT}-ec2-1},{Key=Project,Value=${PROJECT}}]" \
  --query 'Instances[0].InstanceId' --output text)

EC2_2=$(aws ec2 run-instances \
  --image-id $AMI_ID \
  --instance-type $INSTANCE_TYPE \
  --key-name $KEY_NAME \
  --security-group-ids $EC2_SG \
  --subnet-id $SUBNET_PUB2 \
  --iam-instance-profile Arn=$INSTANCE_PROFILE_ARN \
  --user-data "$USER_DATA_2" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${PROJECT}-ec2-2},{Key=Project,Value=${PROJECT}}]" \
  --query 'Instances[0].InstanceId' --output text)

echo "  EC2-1: $EC2_1 | EC2-2: $EC2_2"
echo "  Esperando que las instancias estén en running..."
aws ec2 wait instance-running --instance-ids $EC2_1 $EC2_2

EC2_1_IP=$(aws ec2 describe-instances --instance-ids $EC2_1 \
  --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
EC2_2_IP=$(aws ec2 describe-instances --instance-ids $EC2_2 \
  --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
echo "  EC2-1 IP: $EC2_1_IP | EC2-2 IP: $EC2_2_IP"

# ─── 14. ALB + Target Group + Listener ───────────────────────────────────────
echo "[13/14] Creando Application Load Balancer..."

TG_ARN=$(MSYS_NO_PATHCONV=1 aws elbv2 create-target-group \
  --name ${PROJECT}-tg \
  --protocol HTTP \
  --port 5000 \
  --vpc-id $VPC_ID \
  --health-check-path '/api/status' \
  --health-check-interval-seconds 30 \
  --healthy-threshold-count 2 \
  --unhealthy-threshold-count 3 \
  --query 'TargetGroups[0].TargetGroupArn' --output text)

aws elbv2 register-targets \
  --target-group-arn $TG_ARN \
  --targets Id=$EC2_1,Port=5000 Id=$EC2_2,Port=5000

ALB_ARN=$(aws elbv2 create-load-balancer \
  --name ${PROJECT}-alb \
  --subnets $SUBNET_PUB1 $SUBNET_PUB2 \
  --security-groups $ALB_SG \
  --scheme internet-facing \
  --type application \
  --query 'LoadBalancers[0].LoadBalancerArn' --output text)

aws elbv2 create-listener \
  --load-balancer-arn $ALB_ARN \
  --protocol HTTP --port 80 \
  --default-actions Type=forward,TargetGroupArn=$TG_ARN

echo "  Esperando que el ALB esté activo..."
aws elbv2 wait load-balancer-available --load-balancer-arns $ALB_ARN

ALB_DNS=$(aws elbv2 describe-load-balancers \
  --load-balancer-arns $ALB_ARN \
  --query 'LoadBalancers[0].DNSName' --output text)

# ─── Guardar estado ───────────────────────────────────────────────────────────
echo "[14/14] Guardando IDs de recursos..."
cat > $STATE_FILE << EOF
REGION=${REGION}
PROJECT=${PROJECT}
VPC_ID=${VPC_ID}
SUBNET_PUB1=${SUBNET_PUB1}
SUBNET_PUB2=${SUBNET_PUB2}
SUBNET_PRV1=${SUBNET_PRV1}
SUBNET_PRV2=${SUBNET_PRV2}
IGW_ID=${IGW_ID}
RTB_PUB=${RTB_PUB}
ALB_SG=${ALB_SG}
EC2_SG=${EC2_SG}
RDS_SG=${RDS_SG}
KEY_NAME=${KEY_NAME}
BUCKET=${BUCKET}
RDS_IDENTIFIER=${RDS_IDENTIFIER}
RDS_ENDPOINT=${RDS_ENDPOINT}
EC2_1=${EC2_1}
EC2_2=${EC2_2}
EC2_1_IP=${EC2_1_IP}
EC2_2_IP=${EC2_2_IP}
TG_ARN=${TG_ARN}
ALB_ARN=${ALB_ARN}
ALB_DNS=${ALB_DNS}
DB_MASTER_USER=${DB_MASTER_USER}
DB_MASTER_PASS=${DB_MASTER_PASS}
DB_APP_USER=${DB_APP_USER}
DB_APP_PASS=${DB_APP_PASS}
DB_NAME=${DB_NAME}
EOF

echo ""
echo "=============================================="
echo " ✅ DESPLIEGUE COMPLETADO"
echo "=============================================="
echo " Dashboard : http://${ALB_DNS}"
echo " EC2-1     : http://${EC2_1_IP}:5000  (SSH: ssh -i ${KEY_NAME}.pem ubuntu@${EC2_1_IP})"
echo " EC2-2     : http://${EC2_2_IP}:5000  (SSH: ssh -i ${KEY_NAME}.pem ubuntu@${EC2_2_IP})"
echo " RDS       : ${RDS_ENDPOINT}:3306"
echo "----------------------------------------------"
echo " ⚠️  El Docker Compose tarda ~3-5 min en arrancar."
echo "    Usa verify.sh para comprobar el estado."
echo "=============================================="
