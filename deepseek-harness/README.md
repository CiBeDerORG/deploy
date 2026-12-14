# DeepSeek Harness Docker

应用清单已启用，可通过 EasyNetTopo 应用商店安装；用户真机验收和 DSH 三仓库专项联调尚未完成。仓库版本清单固定 DSH 0.3.0-rc.2 和 dsh-webui-auth 0.4.0，采用原始 Dockerfile 和普通 Compose 构建缓存，不在安装前额外查询 npm，也不禁用缓存。升级通过修改中央版本清单及快照中的版本号完成；原始构建层同时包含 APT 和 npm 安装，版本变化或基础镜像变化时仍可能重新执行 APT。0.4.x 使用新认证 Provider 契约，保留旧版检查；版本升级须通过认证和健康检查。应用安装包携带由中央 lib/versions.env 生成的版本快照 deploy/versions.env，CI 检查两者一致；不依赖宿主历史共享版本读取器。修改版本策略时需同步生成快照。

## 1. 配置

Linux 默认软件根目录 /opt/software，fnOS 默认 /vol3/1000/software。运行配置位于 <SOFTWARE_ROOT>/deepseek-harness/config/.env，默认回环 IPv4 127.0.0.1、端口 3080，工作目录留空时使用应用内 workspace，不存在时自动创建。安装程序自动选择非 root 运行身份：优先保留已有容器或认证数据目录的身份，首次 Linux/fnOS 安装优先使用已有工作目录的非 root 所有者，否则使用 1000:1000；macOS 使用登录用户。UID/GID 无需填写，旧配置字段不再生效。启动前在实际容器内验证数据及工作目录的读写；Linux/fnOS 必要时仅对所选工作目录本身增加所有者权限或用户 ACL（需 setfacl 和支持 ACL 的文件系统）。不会递归修改已有项目文件或认证数据；已有子目录及文件权限仍须允许该用户访问。macOS 还需 Docker Desktop 文件共享允许访问。绑定支持 0.0.0.0（发布至所有 IPv4 网卡）、127.0.0.1（仅本机）或指定 IPv4。使用 0.0.0.0 时安装脚本枚举本机现有 IPv4 并配置 DSH 原生信任地址，初始化链接使用默认路由对应的真实 IPv4（其次首个非回环 IPv4，最后回环），不使用 0.0.0.0。全网卡模式也支持通过同一映射端口访问的 NAT 公网 IPv4，不需额外填写公网 IP；外部网关严格校验数字 IPv4 Host 与同源 Origin，再转换到核心已有受信任地址，并将登录跳转恢复为浏览器访问地址。不接受任意域名或不同端口，指定 IPv4 模式仍只接受指定地址。初始化查询返回的仍是宿主实际 IP，不自动探测公网 IP。secrets 不需用户输入。

APT 软件源为可选普通配置 `DSH_APT_MIRROR`，默认留空（Debian 官方源 `deb.debian.org`）。腾讯云或国内服务器可在应用安装配置或运行配置 `.env` 中设置 `DSH_APT_MIRROR=mirrors.cloud.tencent.com`，保存后执行更新。仅修改构建镜像中的 Debian 主源及安全更新源，保留原签名验证，不改变宿主机配置、npm 源或 Docker 缓存策略。更改软件源后需要重新构建相应层。

npm 软件源为独立可选配置 `DSH_NPM_REGISTRY`，默认留空使用 `https://registry.npmjs.org/`。腾讯云服务器建议设置 `DSH_NPM_REGISTRY=https://mirrors.tencent.com/npm/`，也支持 `https://registry.npmmirror.com/`。地址需保留末尾斜杠。构建期间 npm 安装 DSH、pnpm，及运行期间通过 pnpm 安装认证插件时均使用所选源；不修改宿主机 npm 配置，不关闭 TLS 证书校验，不改变固定版本或禁用构建缓存。镜像站同步延迟、外部下载地址及网络质量仍可能影响安装。已有正确版本的认证插件不会重复安装。

## 2. 环境

Docker Engine、Compose v2（支持 up --wait）、可访问 npm 和基础镜像仓库。amd64/arm64 和 macOS 均需真实环境验证；Linux/fnOS CLI 为候选入口，macOS CLI 尚未适配、Windows 不支持。仅发布 Web 网关端口，内部 DSH 端口 3081 不发布。不要加入不可信共享 Docker 网络，不建议暴露公网；当前为 HTTP 直连，HTTPS 接入须单独验收。

## 3. 初始化凭据

dsh-webui-auth 在未初始化时自动生成 Setup Token，用户在插件登录页面创建账号。初始化完成后不再返回令牌；未初始化时重启可能换新令牌。仅通过受控结果查询脚本读取当前凭据，不写入安装日志或任务历史。上游日志可能含凭据，当前不保存、不转发；因此上游故障诊断细节受限。

具有主机管理权限的操作者可私下执行 <SOFTWARE_ROOT>/deepseek-harness/deploy/get-install-result.sh；其 stdout 是敏感 JSON，禁止共享和记录到 CI 日志。EasyHostAgent 和 EasyNetTopo main 分支已合并初始化查询接口和弹窗，尚未真实联调。

上游认证说明：https://github.com/Yuuz12/dsh-webui-auth/blob/main/README.md

## 4. 安装（仅开发验收）

在完整 deploy main 分支执行 sudo bash deploy.sh env，再执行 sudo bash deploy.sh deepseek-harness sync，按需编辑 .env，最后 sudo bash deploy.sh deepseek-harness install。检查容器健康并访问配置的 IP 和端口。镜像、插件兼容性、真实登录和跨仓库流程尚待验证。

## 5. 卸载

sudo bash deploy.sh deepseek-harness uninstall。仅移除该 Compose 项目的容器和网络，保留数据、工作目录、账号、会话和镜像。

## 6. 更新

sudo bash deploy.sh deepseek-harness update。保留配置和数据，不主动重置账号；升级前需验证版本兼容和登录、HTTP API、WebSocket 等实际行为。
