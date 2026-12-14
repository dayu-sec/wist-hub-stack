# wist-hub 控制台的站点配置**模板**（handlebars，由 `gx run localize` 渲染）。
# src: `sys/configs/web/nginx.conf.tpl`
# dst: `configs/web/nginx.conf`（compose 挂到 /etc/nginx/conf.d/default.conf）
#
# 这份模板里**没有**站点相关的量（整份文件没有一个占位符）：`server_name _` 是有意的 ——
# 入口只有一张证书（SAN 同时含域名 / localhost / 127.0.0.1）、只有一个 server。
# 走 tpl 只为了「跟版本走」：新版本给 nginx 加了 location，升级后不会再停留在旧文件上。
#
# 证书目录 `identity/web` 挂到 `/certs`；证书由 `sys/scripts/init-web-tls.sh <域名>` 生成
# （两级：web CA + 叶），把 `identity/web/public/web-ca.crt.pem` 导入浏览器信任库一次即可免提示。

# ── 80：只留健康检查（健康检查不走证书，避免证书过期把容器拖成 unhealthy）──
# 注意：本端口**不发布到宿主**；对外只有 443。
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

# ── 443：真正的入口 ──────────────────────────────────────────────────────────
server {
    listen 443 ssl;
    server_name _;

    ssl_certificate     /certs/public/web-tls.crt.pem;
    ssl_certificate_key /certs/private/web-tls.key.pem;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 10m;

    root /usr/share/nginx/html;
    index index.html;

    gzip on;
    gzip_proxied any;
    gzip_vary on;
    gzip_min_length 1024;
    gzip_comp_level 5;
    gzip_types application/json application/javascript text/javascript text/css
               text/plain text/xml application/xml image/svg+xml;

    # 容器重建后 IP 会变：用变量 + resolver 让 nginx 按 TTL 重新解析（Docker 内嵌 DNS）。
    # 直接写 `proxy_pass http://ctrl:19300;` 只在启动时解析一次，上游一重建
    # 就会拿着旧 IP 回 502（症状：页面能开、所有 /api 挂掉）。
    # 上游名用 compose 的**服务名**（`ctrl`）：容器名带项目前缀（`wist-hub-stack-ctrl`），
    # 只有服务名才是跨项目稳定的网络别名。
    resolver 127.0.0.11 valid=10s ipv6=off;

    # 管理面：浏览器只跟本容器说话；令牌由浏览器自带 Authorization 头转发。
    location /api {
        set $hub_ctrl_upstream ctrl:19300;
        proxy_pass http://$hub_ctrl_upstream;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Authorization $http_authorization;
        proxy_read_timeout 60s;
    }

    # ctrl 的自查（进程 / 账本 / 轮询 / 凭据状态）：页面顶部的状态条用它。
    location = /healthz {
        set $hub_ctrl_health ctrl:19300;
        proxy_pass http://$hub_ctrl_health;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_read_timeout 10s;
    }

    # 开放面是**另一个监听**（/open/v1/*）：控制台入口不代理它，
    # 显式 404——不要让 SPA 回退把 "开放面在控制台后面" 演成真的。
    location /open {
        return 404;
    }

    # SPA 路由回退。图标与入口 HTML 不缓存（换版本后要能立刻拿到新 bundle）。
    location ~* ^/(favicon\.(svg|ico)|apple-touch-icon\.png)$ {
        add_header Cache-Control "no-cache, max-age=0, must-revalidate";
        try_files $uri =404;
    }

    location = /index.html {
        add_header Cache-Control "no-cache, max-age=0, must-revalidate";
    }

    location = / {
        add_header Cache-Control "no-cache, max-age=0, must-revalidate";
        try_files /index.html =404;
    }

    location / {
        try_files $uri $uri/ /index.html;
    }
}
