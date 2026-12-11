# 应用商店通用契约

新增应用只修改 Deploy 仓库。EasyNetTopo 读取固定 Git Commit 的定义、生成安装表单和候选包；EasyHostAgent 验证包、执行字段权限、写入主机配置并运行生命周期脚本。平台不按应用名称注册字段或图标，不增加定义管理页面。

## 仓库中的文件

EasyNetTopo 同步固定的 Git 提交，在仓库内读取名为 `app.yaml` 或 `app.yml` 的文件。商店使用配置中的 `id` 标识应用，同一个源内的 ID 必须唯一。顶层 `enabled` 默认为 `true`。设为 `false` 后，下次成功同步时该应用会从可选应用列表隐藏，主机上已有的文件和数据会保留。

每个应用可在自己的 `app.yaml` 中声明数值字段 `sort_order`，例如 `sort_order: 20`。商店按数值升序展示，未声明的条目排在有值的条目之后。同值或都未声明时按应用名称排序。首次启用该字段前先升级 EasyNetTopo，以便控制端校验新版清单。后续调整排序值只需刷新应用源。EasyHostAgent 的原生管理卡片通过 `easyhostagent/app.yaml` 声明展示顺序。

展示条目和 macOS 原生安装条目都可位于任意目录。两者共用 `id`、`name`、`summary`、`category`、`enabled` 和可选的 `icon`。图标路径相对于配置文件所在目录。每份配置选择一种模式。

- `catalog_only: true` 发布展示卡片，适用于通过其他方式安装的工具。
- `native_install: macos_homebrew` 允许在已配对的 Mac 上调用 EasyHostAgent 内置的 Homebrew 安装器。当前支持的应用 ID 为 `maestro`。安装器由 Agent 决定依赖与配方，清单只声明安装能力。

Maestro 的完整原生安装配置如下。

```yaml
native_install: macos_homebrew
enabled: true
id: maestro
name: Maestro
summary: Android 界面自动化工具，通过 Homebrew 安装在所选 Mac 上，可使用 ADB 连接安卓设备并执行 YAML 流程。
category: developer
```

需要通过主机代理执行生命周期操作的应用沿用完整部署清单。包文件、脚本、配置与权限按原有契约校验。v2 应用的布局如下。

```text
<应用>/
  app.yaml                     # schema_version: 2；元数据、运行方式、端口、生命周期、包文件
  config.yaml                  # 普通配置定义
  secrets.yaml                 # 密钥定义，默认值只能为空，禁止提交真实凭据
  assets/icon.svg              # 也支持 png、webp；单文件不超过 128 KiB
  deploy/
    docker-compose.yaml
    install.sh
    update.sh
    uninstall.sh
    config.env.example         # 自动生成，不手工维护
    config.secrets.example     # 自动生成，不手工维护
```

`app.yaml` 使用以下引用；安装包必须列出两份定义和两份生成模板，以及脚本实际使用的公共库。图标由控制端读取，不必下发主机。

```yaml
schema_version: 2
configuration:
  config: config.yaml
  secrets: secrets.yaml
icon: assets/icon.svg
```

两份定义都使用 `fields` 数组，字段的存储目标由所在文件决定，不再重复填写 `target`：

```yaml
fields:
  - key: APP_HTTP_PORT
    label: 访问端口
    custom_input: true
    type: port
    description: 应用在目标主机上的访问端口
    required: true
    default: 8080
    editable: true
```

- `custom_input` 必填：关闭时不提供页面输入；后端保留已有值，缺失时使用默认值。
- `editable` 默认 `true`：开启页面输入但设为 `false` 时显示只读字段。隐藏或只读字段不得由请求覆盖。
- `type` 支持 `string`、`number`（整数）、`boolean`、`port`、`ipv4`、`secret`。默认值必须符合对应类型；密钥类型只允许出现在 `secrets.yaml`。
- `label`、`description`、`required`、`default` 必填；继续支持已有上下限、长度和模式约束，不额外增加密码要求。
- `generated_by_script` 沿用现有安全生成契约：只有脚本确实生成并持久化可选密钥时才声明。必填、不可输入且没有默认值或生成机制的定义无效。
- 图标可省略，页面显示统一文字占位；声明后文件缺失、格式错误或含活动 SVG 内容会被拒绝。当前应用附带可替换的文字图标，不代表第三方官方标志。

维护 YAML 后执行：

```bash
python3 tools/validate_app_manifest.py --write-defaults --all
python3 tools/validate_app_manifest.py --examples --all
python3 -m unittest discover -s tests/contracts -p 'test_*.py'
```

在 Git 检出目录中，`--all` 校验 Git 已跟踪的清单。检查尚未加入 Git 的文件时，可以直接传入文件路径，例如 `python3 tools/validate_app_manifest.py maestro/app.yaml`。该维护工具使用 PyYAML、jsonschema（与 CI 相同）；目标主机脚本使用生成模板，不新增 Python、YAML 解析器或 yq 运行依赖。CI 检查模板与定义完全一致。

## 清单驱动的单选与条件字段

应用配置定义支持通用的 `options` 和 `visible_when` 元数据，无需 EasyNetTopo 按应用 ID 或配置键编写专用表单：

```yaml
fields:
  - key: APP_ROLE
    label: 运行角色
    type: string
    required: true
    default: cloud
    custom_input: true
    editable: true
    options:
      - { label: 云端配置中心, value: cloud }
      - { label: 普通节点, value: intranet }
  - key: APP_WEB_URL
    label: Web API 地址
    type: string
    required: true
    default: ''
    custom_input: true
    editable: true
    visible_when: { field: APP_ROLE, equals: cloud }
```

- `options` 仅用于字符串字段；`label` 是界面显示文案，`value` 是提交值。非空默认值必须匹配其中一个选项。
- `visible_when` 根据另一个无条件显示的字符串单选字段进行相等匹配；依赖字段必须存在，条件值必须是该字段声明的选项之一。
- 未声明这两项元数据的旧字段继续按原有输入控件显示。隐藏字段仍保留定义默认值，但页面不展示、不校验、不提交；服务端也会拒绝手工提交隐藏字段。
- 条件字段可以设置 `required: true`：只在其显示时执行必填校验。角色切换不会把另一角色的旧输入值提交给安装任务。

EasyTier 使用 `EASYTIER_ROLE` 作为单选字段：主机名、组网端口、RPC 端口和特权模式是通用字段；Web、Config Server、Web API 和注册控制字段只在 `cloud` 显示；远端配置中心地址只在 `intranet` 显示。
## 主机配置与旧版本迁移

实际值位于 `<SOFTWARE_ROOT>/<应用>/config/.env` 和 `config/.secrets`，数据位于应用的 `data/`。文件按 0600 保存；仓库定义不是运行时配置。OpenCode 原生 `config/opencode.jsonc` 保留，首次补齐、更新不覆盖；维护组可编辑原生配置文件，部署凭据仍为 root 专属。

全局 `<SOFTWARE_ROOT>/deploy/.env` 保留软件根目录、时区、镜像源、共享访问地址等公共设置，其他未迁移服务继续使用原契约。新全局模板不再声明五个已迁移应用的专有键。已有全局文件不删除应用旧值：新应用文件缺失的字段才从旧文件导入，已有值（包括显式空值）优先；重试、更新及卸载不重置已有非空密钥。

仅迁移定义中声明的键，不复制其他应用的密钥。重复键、异常文件类型或符号链接安全失败。应用运行期原生配置与密钥默认随卸载保留。

## 安装、更新与卸载

先使用包含本契约的代码版本。发布顺序为：更新支持 v2 的 Agent、更新 EasyNetTopo，再刷新包含 v2 应用的 Git 来源。控制端会在传包前核对 Agent 支持的清单版本。v1 来源仍可读取，继续使用旧全局配置；不能把 v2 直接交给旧 Agent。

EasyNetTopo 中选择已配对主机和应用，点击安装，只填写显示且可编辑的预定义字段。定义、模板、脚本来自同一 Commit，并由包摘要和逐文件摘要绑定；密钥不写入目录数据库或响应日志。

Linux / fnOS CLI（将 `sub2api` 换成目标应用）：

```bash
sudo bash deploy.sh env
sudo bash deploy.sh sub2api sync
# 编辑 <SOFTWARE_ROOT>/sub2api/config/.env 和 .secrets 后：
sudo bash deploy.sh sub2api install
sudo bash deploy.sh sub2api update
sudo bash deploy.sh sub2api uninstall
```

`sync` 只同步文件并初始化缺失配置，不启动容器；安装与更新仍使用已有脚本。默认卸载只移除本应用容器/网络，不删除数据、配置、密钥或镜像，不执行数据清除。

Windows Docker 入口：

```powershell
.\deploy.ps1 env
.\deploy.ps1 sub2api sync
# 编辑 <SOFTWARE_ROOT>\sub2api\config\.env 和 .secrets 后：
.\deploy.ps1 sub2api install
.\deploy.ps1 sub2api update
```

PowerShell 沿用原入口支持范围，没有新增 `uninstall` 命令；卸载可在应用 `deploy` 目录执行 `docker compose down`，需要配置插值的应用先按其说明提供配置。Windows 密钥文件使用现有 ACL 保护；真实 Docker Desktop 和 ACL 行为须在 Windows 验收。

## 凭据与验收

Sub2API 的数据库、Redis、JWT、TOTP 密钥和 OpenCode 密码按现有脚本首次留空生成；Mihomo 的内核/API 与控制令牌沿用现有生成逻辑。Sub2API 缺省管理员凭据、Qoder2API 缺省 API Key 由上游首启处理。Portainer 管理员密码必须手工提供，沿用已有至少 12 字符检查；Sub2API 非空管理员密码沿用官方 8–72 UTF-8 字节检查。其他凭据不新增格式或复杂度要求。详情与访问端口见各应用 README。

生成的部署密钥保存在应用 `config/.secrets`。例如在私有终端只查看一个字段（结果不要分享或写入 CI）：

```bash
sudo sed -n '/^SUB2API_POSTGRES_PASSWORD=/p' /software/sub2api/config/.secrets
```

将 `/software` 换成实际软件根目录，fnOS 可能是 `/vol3/1000/software`。官方首启生成的管理员凭据按应用 README 的日志方法读取。

Docker 应用沿用清单声明的平台、架构及 Docker Engine / Compose v2 要求，不新增硬件最低配置。验收需覆盖新安装、旧全局配置迁移、同机两个应用隔离、更新保留凭据、卸载保留数据、旧 Agent 拒绝 v2、图标回退与只读字段。`docker compose -f <SOFTWARE_ROOT>/<应用>/deploy/docker-compose.yaml ps` 或 `docker ps` 可查看状态；真实安装、端口连通及 NAS/Windows 权限须单独验证，契约测试不代表真机部署通过。


## macOS 应用市场安装 / 更新 / 卸载

macOS Apple Silicon 主机使用当前登录用户的 Docker Desktop，不以 root 启动 EasyHostAgent。应用市场仍调用每个应用原有的 `deploy/install.sh`、`update.sh` 和 `uninstall.sh`，不另建一套容器生命周期接口。

- Agent 向脚本传入 `EASYHOSTAGENT_PLATFORM=macos`，并将 `DOCKER_HOST` 固定到当前用户的 Docker Desktop Unix Socket；PATH 包含 Docker Desktop 与 Homebrew 常见 CLI 目录。
- Linux / fnOS 仍按原契约要求 root；macOS 跳过仅为 Linux 主机准备的 root / chown 操作，配置文件由当前登录用户持有并保持 0600。
- 通过共享的 `deploy/lib/platform.sh` 处理 macOS 的 BSD `sed -i` 语法和权限差异。安装包仍使用同一 Compose 文件、镜像、配置字段和应用脚本。
- 目前应用清单中的五个 Docker Compose 应用声明支持 macOS ARM64；需先启动 Docker Desktop 并确认当前用户可以运行 `docker info` 与 `docker compose version`。

应用数据卷与配置的保留策略仍以各应用原有 `uninstall.sh` 为准；不会因 macOS 适配额外删除卷或数据。

## Docker 自定义端口映射（通用字段与公共执行层）

已接入公共端口映射模块的应用，可在 config.yaml 声明可选 `port_ranges` 字段 `EASY_DOCKER_EXTRA_PORTS`。EasyNetTopo 根据字段类型渲染多段起止端口组件，Agent 独立校验区间和清单中固定 TCP 端口冲突。该类型是 v2 扩展，使用前需升级两个 Easy 项目。沿用现有通用安装表单、配置权限和 .env 持久化，无需按应用 ID 注册字段。空字符串不增加映射，单个端口或连续范围使用逗号分隔，如 3000,18000-18049。第一阶段仅支持 TCP、同端口映射、继承应用绑定 IPv4、最多 100 个端口。

运行能力由应用源的固定文件 `deploy/docker-port-mapping.env` 声明，不在 EasyNetTopo 或 Agent 中按应用名注册。例如：

```dotenv
PORT_MAPPING_SERVICE=deepseek-harness
PORT_MAPPING_CONFIG_KEY=EASY_DOCKER_EXTRA_PORTS
PORT_MAPPING_BIND_ADDRESS_KEY=DSH_BIND_IP
PORT_MAPPING_RESERVED_PORTS=3080
PORT_MAPPING_RESERVED_KEYS=DSH_PORT
```

`PORT_MAPPING_RESERVED_PORTS` 为清单所有 TCP 容器端口（升序去重），`PORT_MAPPING_RESERVED_KEYS` 为对应宿主端口配置键（字典序去重）。维护工具强制核对 Compose 服务、网络模式、字段类型、全部已有端口及保留字段，并要求声明文件和公共模块列入安装包。应用生命周期入口一次性接入 `deploy_prepare_port_mapping "$BASE_DIR"` 和 `deploy_compose_with_ports` 后，只需修改源的配置定义及能力声明即可启用或关闭；公共脚本按字面读取声明，不执行文本。源移除端口字段时不再使用宿主遗留的声明或配置值。生成的 docker-compose.easy.yaml 不提交 Git，不能覆盖原始 Compose 文件。空配置不加载旧覆盖文件。已明确指定 -f 的历史应用需要一次性接入公共函数；不能仅新增字段就声称未接入的应用已支持。安装包必须包含公共模块。Linux/fnOS 和 macOS 仍沿用现有部署入口。

额外端口不自动获得应用 WebUI 的认证，也不自动开放防火墙。公共模块拒绝重复、倒置、越界及应用保留端口；其他容器或宿主机的真实端口冲突由 Docker 启动结果最终判定。配置变更需通过现有容器重建流程生效。原始应用数据和凭据的保留规则不变。

本阶段 DeepSeek Harness 为首个接入应用。当前以固定源能力文件作为声明入口，不额外引入顶层 capabilities 节点；宿主其他应用端口预检和已安装服务配置编辑尚待实现；未接入公共 Compose 执行入口的历史应用不会自动获得实际映射。

### 已安装端口配置编辑

可选固定入口 `deploy/reconfigure-ports.sh` 须在应用包中以 0755 声明。它只能应用已保存的端口配置，使用已安装本地镜像和既有数据/工作目录，不允许拉取或构建镜像。Agent 使用安装记录对应的固定包验证脚本和配置，编辑仅限可写的 `port_ranges` 字段，不传递密钥。失败时由 Agent 尝试恢复原配置及容器。旧安装先正常更新至包含入口的版本，再进行端口配置编辑。DSH 为首个接入应用。

### 既有桥接网络应用公共入口

AutoGLM-GUI、Mihomo、OpenCode、Portainer、Qoder2API Hub、Sub2API 已一次性接入公共端口映射模块的安装/更新入口；缺省没有能力声明，不新增监听端口。开启时在源中新增 port_ranges 字段、生成默认模板，并将固定 docker-port-mapping.env 加入安装包。没有绑定 IPv4 字段的应用需在源配置中新增一个，仅作为额外端口的绑定地址。卸载按已有 Compose 项目执行 down，不要求有效的额外端口配置。

EasyTier 使用 host 网络，不使用 Docker published ports。EasyNetTopo 自身使用受保护的自更新链路，暂不开放额外端口编辑。七个桥接应用已预置 reconfigure-ports.sh。启用能力后即可进行即时编辑，不重新拉取或构建镜像。Sub2API 仅支持业务服务 sub2api 的即时编辑，不修改数据库与 Redis 的容器；其他应用仅支持自身业务服务。未声明可编辑范围字段时 Agent 不展示端口编辑。

契约测试在隔离目录中复制 AutoGLM-GUI，仅增加源配置、声明及包清单，保持安装脚本和原始 Compose 字节不变；检查开启及清空范围的 Compose 命令，并在 CI 中用真实 Docker Compose config 验证最终合并端口。该测试不拉取或启动 AutoGLM 镜像。

即时编辑通过现有容器标签及实际镜像 ID 核验当前本地镜像，镜像引用已变化时拒绝隐式升级。保留已配置凭据和工作目录，不运行首次初始化。Agent 在配置写入之前探测目标 IPv4 的新增 TCP 端口；宿主机进程占用、地址不可用或权限不足会阻止变更，现有自有映射跳过探测。该预检不能消除释放探测端口后的竞争，最终仍以 Docker 启动为准。
