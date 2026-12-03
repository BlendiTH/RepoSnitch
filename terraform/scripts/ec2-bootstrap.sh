#!/bin/bash
set -Eeuo pipefail

exec > >(tee -a /var/log/ec2-bootstrap.log | logger -t ec2-bootstrap) 2>&1

aws_region="us-east-1"
s3_bucket="reposnitch-protected-298526054328-us-east-1"
s3_key="target-level/reposnitch-app.zip"
app_root="/opt/reposnitch"
app_dir="$app_root/app"

echo "starting RepoSnitch provisioning"

# install dependencies
dnf install -y git python3 python3-pip nginx unzip

# deploy application
aws s3 cp "s3://$s3_bucket/$s3_key" /tmp/reposnitch-app.zip \
    --region "$aws_region" \
    --only-show-errors

mkdir -p "$app_root"
unzip -q -o /tmp/reposnitch-app.zip -d "$app_root"

test -f "$app_dir/app.py"
test -f "$app_dir/scanner.py"
test -f "$app_dir/requirements.txt"
test -f "$app_dir/templates/index.html"
test -f "$app_dir/templates/results.html"

useradd --system --user-group \
    --home-dir "$app_root" \
    --shell /sbin/nologin reposnitch 2>/dev/null || true

python3 -m venv "$app_root/venv"

"$app_root/venv/bin/pip" install \
    --no-cache-dir \
    -r "$app_dir/requirements.txt"

chown -R reposnitch:reposnitch "$app_root"

# configure gunicorn
cat > /etc/systemd/system/reposnitch.service <<'SERVICE'
[Unit]
Description=RepoSnitch application
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=reposnitch
Group=reposnitch
WorkingDirectory=/opt/reposnitch/app
Environment=PYTHONUNBUFFERED=1
Environment=HOME=/opt/reposnitch
ExecStart=/opt/reposnitch/venv/bin/gunicorn --workers 1 --threads 2 --bind 127.0.0.1:8000 --timeout 240 app:app
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
SERVICE

# configure nginx

# configure nginx
cat > /etc/nginx/nginx.conf <<'NGINX'
user nginx;
worker_processes auto;
error_log /var/log/nginx/error.log warn;
pid /run/nginx.pid;

include /usr/share/nginx/modules/*.conf;

events {
    worker_connections 1024;
}

http {
    log_format main '$remote_addr - $remote_user [$time_local] "$request" '
                    '$status $body_bytes_sent "$http_referer" '
                    '"$http_user_agent" "$http_x_forwarded_for"';

    access_log /var/log/nginx/access.log main;

    sendfile on;
    tcp_nopush on;
    keepalive_timeout 65;

    include /etc/nginx/mime.types;
    default_type application/octet-stream;

    server {
        listen 80 default_server;
        listen [::]:80 default_server;

        server_name _;

        location / {
            proxy_pass http://127.0.0.1:8000;
            proxy_http_version 1.1;

            proxy_set_header Host $host;
            proxy_set_header X-Real-IP $remote_addr;
            proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto $scheme;

            proxy_connect_timeout 10s;
            proxy_read_timeout 240s;
        }
    }
}
NGINX

nginx -t

# start services
systemctl daemon-reload
systemctl enable reposnitch nginx
systemctl restart reposnitch nginx

# verify deployment
for attempt in $(seq 1 30); do
    if curl -fsS http://127.0.0.1:8000/health; then
        echo
        curl -fsS http://127.0.0.1/health
        echo

        install -d /var/lib/reposnitch
        date -u +"%Y-%m-%d %H:%M:%S UTC" \
            > /var/lib/reposnitch/user-data-complete

        echo "RepoSnitch provisioning completed"
        exit 0
    fi

    sleep 2
done

echo "RepoSnitch health check failed"
systemctl status reposnitch --no-pager || true
journalctl -u reposnitch --no-pager -n 50 || true
exit 1
