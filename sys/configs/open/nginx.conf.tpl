# wist-hub 开放面入口（独立 nginx）。
#
# 只代理 `/open/v1/*` 与 `/livez` 到 ctrl:19301，其余一律 404：
# 管理面（`/api/*`）**不会**出现在这个入口上，反过来控制台入口也不代理 `/open`。
# TLS 在这里终止；证书与控制台共用一套 web CA（SAN 由 OPEN_DOMAIN 追加）。
#
# 80 只留健康检查（容器探活不走证书）；正式流量只走 443。

server {
    listen 80;
    server_name _;

    location = /healthz {
        access_log off;
        add_header Content-Type text/plain;
        return 200 'ok';
    }

    location / {
        return 404;
    }
}

server {
    listen 443 ssl;
    server_name _;

    ssl_certificate     /certs/public/web-tls.crt.pem;
    ssl_certificate_key /certs/private/web-tls.key.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 10m;

    # ctrl 重建后 IP 会变：用变量 + Docker DNS 按 TTL 重新解析。
    resolver 127.0.0.11 valid=10s ipv6=off;

    # 探活（匿名，零信息量）：只证明入口到 listener 这段是通的。
    location = /livez {
        set $hub_ctrl_open ctrl:19301;
        proxy_pass http://$hub_ctrl_open;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_read_timeout 10s;
    }

    # 开放面契约：令牌由调用方自带，入口只透传 Authorization。
    location /open/v1/ {
        set $hub_ctrl_open ctrl:19301;
        proxy_pass http://$hub_ctrl_open;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Authorization $http_authorization;
        proxy_read_timeout 60s;
    }

    location / {
        return 404;
    }
}
