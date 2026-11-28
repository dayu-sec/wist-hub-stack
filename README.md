# warp-hub-stack

`warp-hub` 套件的**部署栈**（`gops`；P1，未生成）。

## 组成

| 服务 | 说明 |
|---|---|
| `warp-hub-ctrl` | 分发引擎 + 管理面；唯一持有各云 push 凭据的进程 |
| `warp-hub-web` | 只读控制台（nginx 静态 + 反代到 ctrl） |
| `postgres` | 账本（`hub_run` / `hub_target` / `hub_blob`） |
| 反代 | 唯一浏览器入口（TLS 在 web 容器里终结，与 field 栈同一套） |

## 生成方式

```bash
gops sys new            # 在空目录里生成 sys/ 骨架
# 然后在 sys/setting/vars.yml 里登记三个镜像 tag：
#   WARP_HUB_CTRL_IMAGE_TAG / WARP_HUB_WEB_IMAGE_TAG / PG_IMAGE_TAG
```

## 部署位置

香港主机（只出不进）：管理面只绑回环 / VPN；不出公网入站。见设计稿 §11.1。

## 密钥

- `WARP_HUB_DB_URL`、`WARP_HUB_ADMIN_TOKEN`
- 各云 push 凭据：`TCR_USERNAME` / `TCR_PASSWORD`、`ACR_*`、`SWR_*`（按目标登记）
- 全部走 `${SEC_…}` / 栈的 `sec-value.yml`，不写入任何入库文件。

## 设计

需求与方案见 [`../warp-hub-ctrl/docs/artifact-and-image-distribution.md`](../warp-hub-ctrl/docs/artifact-and-image-distribution.md)。
