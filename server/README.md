# SignDock 安装服务

这是可选的、自部署的 HTTPS 安装中转。签名仍在 iPhone 内完成；服务只接收用户选择上传的 IPA，不接收 P12、密码或 Apple API 私钥。签名包会包含其公开证书和描述文件，拥有安装链接的人在链接有效期内可以下载它。

## 部署

准备一个指向服务器的域名，开放 80/443，安装 Docker Compose。在本目录创建未提交的 `.env`：

```dotenv
SIGNDOCK_DOMAIN=install.example.com
SIGNDOCK_TOKEN=replace-with-a-random-token-of-at-least-32-characters
```

用 `python3 -c 'import secrets; print(secrets.token_urlsafe(48))'` 生成访问令牌，替换示例值。不要把令牌提交到 Git 或公开分享。

```bash
docker compose up -d --build
```

Caddy 自动申请受信任的 HTTPS 证书。将 `https://install.example.com` 和相同令牌填入 SignDock → 设置 → 安装服务。不要直接把 relay 的 8080 端口暴露到公网；它仅供反向代理使用。已有反向代理可直接运行 `relay.py`，默认监听 127.0.0.1:8080。

## 使用

1. 在 SignDock 导入证书、主 App 和每个扩展对应的描述文件，完成本地签名。
2. 在签名结果里点“安装”，核对上传的域名，上传此 IPA。
3. 点“交给 iOS 安装”，系统接手后回桌面查看。客户端无法通过公开 API 得到安装完成回调。
4. 可立即删除服务器包；否则默认 15 分钟后链接失效，清理任务每分钟运行。未完成上传中断后删除，遗留临时文件最长一小时后清理。

个人开发者的 Development/Ad Hoc 包仍要求描述文件覆盖设备和所有能力。企业包、开发者模式、设备信任和平台安装规则由 iOS 判断。此服务不改变资格，不验证 Apple 对签名的最终信任，也不承诺任意 IPA 均可安装。新系统首次实际安装需真机验证。

## 协议与限制

- `POST /v1/packages`：Authorization Bearer + 原始 IPA body，必须给出 Content-Length。`X-SignDock-Metadata` 是 UTF-8 JSON 的 Base64，字段为 name、bundle、version、sha256。
- 返回 `id`、`manifestURL`、`expiresAt`；下载 URL 使用独立的随机令牌，不携带服务管理令牌。
- `DELETE /v1/packages/{id}`：需要管理令牌；幂等删除。
- 单包最多 2 GB，默认存储配额 4 GB（`SIGNDOCK_QUOTA`），最多 16 个请求并发。
- 校验传输 SHA-256、归档路径和主 App 元数据；系统负责安装信任验证。
- 不记录访问路径/令牌，未启用 Caddy access log。不要在外部代理开启含完整查询参数的访问日志。
- 默认不做在线备份；如果服务器磁盘有快照/备份，过期清理不会删除这些外部副本。

验证：`python3 -m unittest discover -s server -p 'test_*.py' -v`（在仓库根目录）。

参考：Apple [无线分发要求](https://support.apple.com/guide/deployment/depce7cefc4d/web)。
