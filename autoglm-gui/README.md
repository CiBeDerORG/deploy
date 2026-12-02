# AutoGLM-GUI

AutoGLM-GUI 是用于连接 Android 设备的 Web 自动化控制台。Deploy 使用上游发布的 Docker 镜像，支持从 EasyNetTopo 主机管理安装、更新和卸载。[上游 Docker 文档](https://github.com/suyiiyii/AutoGLM-GUI#-docker-部署详细说明) · [官方镜像](https://github.com/suyiiyii/AutoGLM-GUI/pkgs/container/autoglm-gui)

## 配置文件

部署配置位于 `<SOFTWARE_ROOT>/autoglm-gui/config/.env`。主机管理的安装表单提供这两项，均可沿用默认值。命令行执行 `sync` 后可用文本编辑器修改。

```dotenv
AUTOGLM_GUI_BIND_IP=127.0.0.1
AUTOGLM_GUI_HTTP_PORT=8000
```

`config/.secrets` 由部署入口初始化，保持为空即可。镜像来自 `lib/versions.env` 的 `AUTOGLM_GUI_IMAGE`，当前值固定到官方双架构镜像摘要。项目使用 Deploy 全局镜像源设置。

## 运行条件

- EasyNetTopo 及已配对的 EasyHostAgent 必须支持 v2 应用清单。支持 Linux / fnOS（AMD64、ARM64）和 macOS Apple Silicon（Docker Desktop）。运行安装的主机须已启动 Docker Engine 及 Compose v2，且有可用的宿主机 TCP 端口。
- 监听地址默认是回环地址。远程访问可通过 SSH 隧道，或在受控网络配置专用内网 IPv4，并通过防火墙或带鉴权的 HTTPS 反向代理限制访问。
- 容器使用 Docker bridge，通过 Android 无线调试的 IP 与端口连接。二维码配对和自动发现依赖 mDNS，在 bridge 网络中可能不可用。容器未映射 USB 设备。
- 执行 AI 任务前，在 Web 界面填写可从容器访问的 OpenAI 兼容模型服务地址及模型名称。

## 凭据

上游 Web 面板没有登录认证。安装无需凭据，Deploy 无需为此应用生成密码。模型服务如果要求 API Key，请从提供商获取并在 Web 界面设置。密钥要求由提供商决定，Deploy 不添加格式限制。上游将模型设置保存在 `data/autoglm/config.json`，ADB 使用的设备密钥保存在 `data/adb/`。请将这些目录、备份和日志视为私有数据。

## 安装与检查

在 EasyNetTopo 同步包含本应用的 Deploy Git 来源。在**主机管理 → 应用商店**选中已配对的主机，找到 **AutoGLM-GUI** 后点击**安装**。

命令行可在包含本应用的 Deploy 检出中执行。Linux / fnOS 使用以下命令，macOS 使用登录用户执行同样的命令并去掉 `sudo`。

```bash
sudo bash deploy.sh env
sudo bash deploy.sh autoglm-gui sync
# 如需调整端口或监听地址，编辑 <SOFTWARE_ROOT>/autoglm-gui/config/.env。
sudo bash deploy.sh autoglm-gui install
```

在目标主机打开 [http://127.0.0.1:8000/](http://127.0.0.1:8000/)。从其他电脑访问默认监听端口时，可运行 `ssh -L 8000:127.0.0.1:8000 <主机>`，再访问本机同一网址。自定义端口时请同时调整访问地址和检查命令。

```bash
curl --fail http://127.0.0.1:8000/api/health
docker ps --filter label=com.docker.compose.project=autoglm-gui
docker logs autoglm-gui-autoglm-gui-1
```

## 卸载

从主机管理选择**卸载**，或在 Linux / fnOS 执行如下命令。macOS 去掉 `sudo`。

```bash
sudo bash deploy.sh autoglm-gui uninstall
```

卸载只移除应用容器与 Compose 网络。配置、ADB 密钥、历史、定时任务、日志和镜像均保留。若要彻底清除数据，请在备份并核对路径后单独处理应用的 `data/` 和 `config/`，清除不可逆。

## 更新

通过主机管理更新到应用来源的新修订，或切换到包含新镜像版本的 Deploy 检出后执行以下命令。macOS 去掉 `sudo`。

```bash
sudo bash deploy.sh autoglm-gui update
```

更新根据仓库固定的镜像摘要拉取镜像，保留现有部署配置、模型设置、ADB 密钥和数据。先拉取镜像，再更新容器。
