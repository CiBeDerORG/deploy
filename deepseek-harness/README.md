# DeepSeek Harness Docker（开发候选，暂未发布）

应用清单保持 enabled: false，禁止正式商店安装，等待真实 Docker 和三仓库联调。仓库版本清单固定 DSH 0.2.2-rc.1 和 dsh-webui-auth 0.3.7 候选组合。

## 1. 配置

Linux 默认软件根目录 /opt/software，fnOS 默认 /vol3/1000/software。运行配置位于 <SOFTWARE_ROOT>/deepseek-harness/config/.env，默认回环 IPv4 127.0.0.1、端口 3080，工作目录留空时使用应用内 workspace，运行 UID/GID 均为 1000。自定义工作目录须预先存在且允许指定非 root UID/GID 读写，不递归修改用户目录权限。绑定必须是具体 IPv4，不支持 0.0.0.0。secrets 不需用户输入。

## 2. 环境

Docker Engine、Compose v2（支持 up --wait）、可访问 npm 和基础镜像仓库。amd64/arm64 和 macOS 均需真实环境验证；本分支 Linux/fnOS CLI 为候选入口，macOS CLI 尚未适配、Windows 不支持。仅发布 Web 网关端口，内部 DSH 端口 3081 不发布。不要加入不可信共享 Docker 网络，不建议暴露公网；当前为 HTTP 直连，HTTPS 接入须单独验收。

## 3. 初始化凭据

dsh-webui-auth 在未初始化时自动生成 Setup Token，用户在插件登录页面创建账号。初始化完成后不再返回令牌；未初始化时重启可能换新令牌。仅通过受控结果查询脚本读取当前凭据，不写入安装日志或任务历史。上游日志可能含凭据，当前不保存、不转发；因此上游故障诊断细节受限。

具有主机管理权限的操作者可私下执行 <SOFTWARE_ROOT>/deepseek-harness/deploy/get-install-result.sh；其 stdout 是敏感 JSON，禁止共享和记录到 CI 日志。EasyHostAgent 和 EasyNetTopo 同名功能分支已提交候选接口和弹窗，尚未真实联调。

上游认证说明：https://github.com/Yuuz12/dsh-webui-auth/blob/main/README.md

## 4. 安装（仅开发验收）

在完整 deploy 功能分支执行 sudo bash deploy.sh env，再执行 sudo bash deploy.sh deepseek-harness sync，按需编辑 .env，最后 sudo bash deploy.sh deepseek-harness install。检查容器健康并访问配置的 IP 和端口。镜像、插件兼容性、真实登录和跨仓库流程尚待验证。

## 5. 卸载

sudo bash deploy.sh deepseek-harness uninstall。仅移除该 Compose 项目的容器和网络，保留数据、工作目录、账号、会话和镜像。

## 6. 更新

sudo bash deploy.sh deepseek-harness update。保留配置和数据，不主动重置账号；升级前需验证版本兼容和登录、HTTP API、WebSocket 等实际行为。
