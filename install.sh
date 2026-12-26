#!/bin/bash

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
repo_owner="jack2652"
repo_name="zbputpt2lypclfbjl4ux"
repo_raw_base="https://raw.githubusercontent.com/${repo_owner}/${repo_name}/main"

distro=""
service_manager=""

# check root
[[ $EUID -ne 0 ]] && echo -e "${red}严重错误: ${plain} 请以 root 权限运行此脚本 \n" && exit 1

detect_platform() {
    if [[ -f /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
    elif [[ -f /usr/lib/os-release ]]; then
        # shellcheck disable=SC1091
        . /usr/lib/os-release
    else
        echo -e "${red}无法识别当前发行版: 未找到 os-release${plain}"
        exit 1
    fi

    case "${ID}" in
        alpine)
            distro="alpine"
            service_manager="openrc"
            ;;
        debian|ubuntu)
            distro="debian"
            local init_name=""
            init_name=$(tr -d '[:space:]' < /proc/1/comm 2>/dev/null || true)
            if command -v systemctl >/dev/null 2>&1 && \
                [[ "${init_name}" == "systemd" || -d /run/systemd/system ]]; then
                service_manager="systemd"
            elif command -v service >/dev/null 2>&1; then
                service_manager="sysvinit"
            elif command -v systemctl >/dev/null 2>&1; then
                service_manager="systemd"
            else
                echo -e "${red}Debian/Ubuntu 环境缺少 systemd 或 SysV service 命令${plain}"
                exit 1
            fi
            ;;
        *)
            echo -e "${red}当前仅支持 Alpine、Debian 和 Ubuntu${plain}"
            exit 1
            ;;
    esac

    if [[ "${service_manager}" == "openrc" ]] && ! command -v rc-service >/dev/null 2>&1; then
        echo -e "${red}当前 Alpine 环境缺少 OpenRC 命令 rc-service${plain}"
        exit 1
    fi
    if [[ "${service_manager}" == "systemd" ]] && ! command -v systemctl >/dev/null 2>&1; then
        echo -e "${red}当前 Debian/Ubuntu 环境缺少 systemctl${plain}"
        exit 1
    fi

    echo -e "${green}检测到系统: ${ID}，服务管理器: ${service_manager}${plain}"
}

install_base() {
    echo -e "${yellow}安装系统依赖...${plain}"
    if [[ "${distro}" == "alpine" ]]; then
        if ! apk add --no-cache --update \
            ca-certificates tzdata bash curl wget tar gzip coreutils openssl \
            util-linux util-linux-misc socat procps-ng kmod; then
            echo -e "${red}安装 Alpine 依赖失败${plain}"
            exit 1
        fi
        if ! apk add --no-cache cronie; then
            echo -e "${yellow}警告：未能安装 cronie，已跳过 Xray API 定时检测${plain}"
        fi
        if ! apk add --no-cache fail2ban; then
            echo -e "${yellow}警告：未能安装 fail2ban，面板核心功能仍可使用，但 Fail2ban 菜单不可用${plain}"
        fi
    else
        export DEBIAN_FRONTEND=noninteractive
        if ! apt-get update || ! apt-get install -y \
            ca-certificates tzdata bash curl wget tar gzip coreutils openssl \
            util-linux cron socat procps kmod init-system-helpers; then
            echo -e "${red}安装 Debian/Ubuntu 依赖失败${plain}"
            exit 1
        fi
        if ! apt-get install -y fail2ban; then
            echo -e "${yellow}警告：未能安装 fail2ban，面板核心功能仍可使用，但 Fail2ban 菜单不可用${plain}"
        fi
    fi

    configure_fail2ban
}

configure_fail2ban() {
    local jail_local="/etc/fail2ban/jail.local"

    [[ -f /etc/fail2ban/jail.d/alpine-ssh.conf ]] && rm -f /etc/fail2ban/jail.d/alpine-ssh.conf
    [[ -f /etc/fail2ban/jail.conf ]] || return 0

    if [[ ! -f "${jail_local}" ]]; then
        cp /etc/fail2ban/jail.conf "${jail_local}"
    fi

    for jail in ssh sshd; do
        if grep -q "^\[${jail}\]$" "${jail_local}" && \
            ! grep -A2 "^\[${jail}\]$" "${jail_local}" | grep -q "enabled = false"; then
            sed -i "/^\[${jail}\]$/a enabled = false" "${jail_local}"
        fi
    done

    if [[ -f /etc/fail2ban/fail2ban.conf ]]; then
        sed -i 's/^#allowipv6 = auto/allowipv6 = auto/' /etc/fail2ban/fail2ban.conf
    fi
}

gen_random_string() {
    local length="$1"
    local random_string
    random_string=$(LC_ALL=C tr -dc 'a-zA-Z0-9' </dev/urandom | fold -w "${length}" | head -n 1)
    echo "${random_string}"
}

detect_arch() {
    case "$(uname -m)" in
        x86_64 | x64 | amd64) echo "amd64" ;;
        i?86 | x86) echo "386" ;;
        aarch64 | arm64 | armv8 | armv8*) echo "arm64" ;;
        armv7* | armv7 | arm) echo "armv7" ;;
        armv6* | armv6) echo "armv6" ;;
        armv5* | armv5) echo "armv5" ;;
        s390x) echo "s390x" ;;
        *) return 1 ;;
    esac
}

get_download_url() {
    local tag_version="$1"
    local arch="$2"
    echo "https://github.com/MHSanaei/3x-ui/releases/download/${tag_version}/x-ui-linux-${arch}.tar.gz"
}

get_available_space_mb() {
    local target_path="$1"
    df -Pk "${target_path}" 2>/dev/null | awk 'NR == 2 {print int($4 / 1024)}'
}

check_install_space() {
    local target_path="$1"
    local available_mb=""
    local existing_mb=0
    local required_mb=512

    available_mb=$(get_available_space_mb "${target_path}")
    if ! [[ "${available_mb}" =~ ^[0-9]+$ ]]; then
        echo -e "${red}无法检查 ${target_path} 的可用磁盘空间${plain}"
        return 1
    fi

    if [[ -d "${target_path}/x-ui" ]]; then
        existing_mb=$(du -sm "${target_path}/x-ui" 2>/dev/null | awk 'NR == 1 {print $1}')
        [[ "${existing_mb}" =~ ^[0-9]+$ ]] || existing_mb=0
    fi

    required_mb=$((required_mb + existing_mb))

    if (( available_mb < required_mb )); then
        echo -e "${red}${target_path} 可用空间不足：当前约 ${available_mb} MiB，预计至少需要 ${required_mb} MiB（含现有 x-ui 临时保留空间）${plain}"
        echo -e "${yellow}请先清理磁盘空间后再重试；安装器不会删除现有 x-ui 目录${plain}"
        return 1
    fi
}

version_at_least() {
    local actual="$1"
    local required="$2"
    local actual_major actual_minor actual_patch
    local required_major required_minor required_patch

    [[ "${actual}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]] || return 1
    actual_major="${BASH_REMATCH[1]}"
    actual_minor="${BASH_REMATCH[2]}"
    actual_patch="${BASH_REMATCH[3]}"
    [[ "${required}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]] || return 1
    required_major="${BASH_REMATCH[1]}"
    required_minor="${BASH_REMATCH[2]}"
    required_patch="${BASH_REMATCH[3]}"

    (( 10#${actual_major} > 10#${required_major} )) || \
        { (( 10#${actual_major} == 10#${required_major} && 10#${actual_minor} > 10#${required_minor} )); } || \
        { (( 10#${actual_major} == 10#${required_major} && 10#${actual_minor} == 10#${required_minor} && 10#${actual_patch} >= 10#${required_patch} )); }
}

stage_asset() {
    local asset_name="$1"
    local target_path="$2"

    if [[ -f "${script_dir}/${asset_name}" ]]; then
        cp "${script_dir}/${asset_name}" "$target_path" || return 1
    else
        curl -fL --retry 3 --proto '=https' --tlsv1.2 \
            -o "$target_path" "${repo_raw_base}/${asset_name}" || return 1
    fi
    [[ -s "$target_path" ]]
}

service_stop() {
    if [[ "${service_manager}" == "openrc" ]]; then
        rc-service x-ui stop >/dev/null 2>&1 || true
    elif [[ "${service_manager}" == "systemd" ]]; then
        systemctl stop x-ui.service >/dev/null 2>&1 || true
    else
        service x-ui stop >/dev/null 2>&1 || true
    fi
}

installer_xui_is_running() {
    local proc_dir=""
    local executable=""

    for proc_dir in /proc/[0-9]*; do
        [[ -L "${proc_dir}/exe" ]] || continue
        executable=$(readlink -f "${proc_dir}/exe" 2>/dev/null) || continue
        case "${executable}" in
        /usr/local/x-ui/x-ui|"/usr/local/x-ui/x-ui (deleted)") return 0 ;;
        esac
    done
    return 1
}

installer_process_start_time() {
    local pid="$1"
    local stat=""
    local stat_fields=()

    IFS= read -r stat < "/proc/${pid}/stat" 2>/dev/null || return 1
    stat="${stat##*) }"
    read -r -a stat_fields <<< "${stat}"
    [[ "${stat_fields[0]:-}" != "Z" ]] || return 1
    [[ "${stat_fields[19]:-}" =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "${stat_fields[19]}"
}

stop_installed_xray_processes() {
    local proc_dir=""
    local pid=""
    local expected_start=""
    local actual_start=""
    local executable=""
    local index=0
    local attempt=0
    local failed_pids=""
    local -a pids=()
    local -a starts=()

    for proc_dir in /proc/[0-9]*; do
        [[ -L "${proc_dir}/exe" ]] || continue
        pid="${proc_dir##*/}"
        executable=$(readlink "${proc_dir}/exe" 2>/dev/null || true)
        case "${executable}" in
        /usr/local/x-ui/bin/xray-linux-*) ;;
        *) continue ;;
        esac
        expected_start=$(installer_process_start_time "${pid}" || true)
        [[ "${expected_start}" =~ ^[0-9]+$ ]] || continue
        actual_start=$(installer_process_start_time "${pid}" || true)
        [[ "${actual_start}" == "${expected_start}" ]] || continue
        executable=$(readlink "/proc/${pid}/exe" 2>/dev/null || true)
        case "${executable}" in
        /usr/local/x-ui/bin/xray-linux-*) ;;
        *) continue ;;
        esac
        echo -e "${yellow}强制结束旧 Xray 进程 PID ${pid}...${plain}"
        kill -KILL "${pid}" 2>/dev/null || true
        pids+=("${pid}")
        starts+=("${expected_start}")
    done

    for ((index = 0; index < ${#pids[@]}; index++)); do
        pid="${pids[${index}]}"
        expected_start="${starts[${index}]}"
        for ((attempt = 0; attempt < 2; attempt++)); do
            actual_start=$(installer_process_start_time "${pid}" || true)
            [[ "${actual_start}" == "${expected_start}" ]] || break
            sleep 1
        done
        actual_start=$(installer_process_start_time "${pid}" || true)
        if [[ "${actual_start}" == "${expected_start}" ]]; then
            failed_pids+=" ${pid}"
        fi
    done

    if [[ -n "${failed_pids}" ]]; then
        echo -e "${red}以下旧 Xray 进程在 SIGKILL 后仍未退出：${failed_pids}；为避免遗留进程占用端口，已中止更新${plain}"
        return 1
    fi
}

service_enable() {
    if [[ "${service_manager}" == "openrc" ]]; then
        rc-update add x-ui default
    elif [[ "${service_manager}" == "systemd" ]]; then
        systemctl daemon-reload && systemctl enable x-ui.service
    else
        update-rc.d x-ui defaults
    fi
}

service_start() {
    if [[ "${service_manager}" == "openrc" ]]; then
        rc-service x-ui start
    elif [[ "${service_manager}" == "systemd" ]]; then
        systemctl daemon-reload && systemctl start x-ui.service
    else
        service x-ui start
    fi
}

config_after_install() {
    local existing_username
    local existing_password
    local existing_webBasePath
    local existing_port
    local server_ip
    local settings=""

    settings=$(/usr/local/x-ui/x-ui setting -show true) || return 1
    existing_username=$(awk -F 'username: ' 'NF > 1 {print $2; exit}' <<< "$settings")
    existing_password=$(awk -F 'password: ' 'NF > 1 {print $2; exit}' <<< "$settings")
    existing_webBasePath=$(awk -F 'webBasePath: ' 'NF > 1 {print $2; exit}' <<< "$settings")
    existing_port=$(awk -F 'port: ' 'NF > 1 {print $2; exit}' <<< "$settings")

    if [[ ${#existing_webBasePath} -lt 4 ]]; then
        server_ip=$(curl -fsSL --max-time 10 https://api.ipify.org 2>/dev/null || echo "服务器地址")
        if [[ "${existing_username}" == "admin" && "${existing_password}" == "admin" ]]; then
            local config_webBasePath
            local config_username
            local config_password
            local config_port

            config_webBasePath=$(gen_random_string 15)
            config_username=$(gen_random_string 10)
            config_password=$(gen_random_string 10)

            read -r -p "您是否需要自定义面板端口? (如果不需要自定义, 系统将随机生成端口) [y/n]: " config_confirm
            if [[ "${config_confirm}" == "y" || "${config_confirm}" == "Y" ]]; then
                read -r -p "请输入面板自定义端口: " config_port
                if [[ ! "$config_port" =~ ^[0-9]{1,5}$ ]] || (( 10#$config_port < 1 || 10#$config_port > 65535 )); then
                    echo -e "${red}端口无效，请输入 1-65535 之间的数字${plain}"
                    return 1
                fi
                config_port=$((10#$config_port))
            else
                config_port=$(shuf -i 1024-62000 -n 1)
            fi

            /usr/local/x-ui/x-ui setting -username "${config_username}" -password "${config_password}" \
                -port "${config_port}" -webBasePath "${config_webBasePath}" || return 1
            echo -e "这是全新安装, 出于安全考虑, 会生成随机登录信息:"
            echo -e "###############################################"
            echo -e "${green}用户名: ${config_username}${plain}"
            echo -e "${green}密码: ${config_password}${plain}"
            echo -e "${green}端口: ${config_port}${plain}"
            echo -e "${green}面板路径: ${config_webBasePath}${plain}"
            echo -e "${green}访问面板URL: http://${server_ip}:${config_port}/${config_webBasePath}${plain}"
            echo -e "###############################################"
        else
            local config_webBasePath
            config_webBasePath=$(gen_random_string 15)
            echo -e "${yellow}面板路径缺失或太短, 正在生成一个新的...${plain}"
            /usr/local/x-ui/x-ui setting -webBasePath "${config_webBasePath}" || return 1
            echo -e "${green}新的面板路径: ${config_webBasePath}${plain}"
            echo -e "${green}访问面板URL: http://${server_ip}:${existing_port}/${config_webBasePath}${plain}"
        fi
    elif [[ "${existing_username}" == "admin" && "${existing_password}" == "admin" ]]; then
        local config_username
        local config_password
        config_username=$(gen_random_string 10)
        config_password=$(gen_random_string 10)

        echo -e "${yellow}检测到默认用户名和密码, 需要安全更新...${plain}"
        /usr/local/x-ui/x-ui setting -username "${config_username}" -password "${config_password}" || return 1
        echo -e "生成新的随机登录用户名和密码:"
        echo -e "###############################################"
        echo -e "${green}用户名: ${config_username}${plain}"
        echo -e "${green}密码: ${config_password}${plain}"
        echo -e "###############################################"
    else
        echo -e "${green}用户名, 密码和面板路径已正确设置. 退出...${plain}"
    fi

    /usr/local/x-ui/x-ui migrate
}

setup_xray_watchdog() {
    local cron_file=""
    local cron_line=""
    local log_file="/var/log/x-ui-xray-watchdog.log"

    echo -e "${yellow}配置 Xray API 每 30 秒健康检测...${plain}"
    if [[ "${distro}" == "alpine" ]]; then
        if ! command -v crond >/dev/null 2>&1; then
            echo -e "${yellow}未找到 crond，跳过 Xray API 定时检测${plain}"
            return 0
        fi
        cron_file="/etc/crontabs/root"
        mkdir -p /etc/crontabs
    else
        cron_file="/etc/cron.d/x-ui"
        mkdir -p /etc/cron.d
    fi

    if [[ "${distro}" == "alpine" ]]; then
        cron_line="* * * * * /usr/bin/x-ui watchdog-loop >/dev/null 2>&1"
    else
        cron_line="* * * * * root /usr/bin/x-ui watchdog-loop >/dev/null 2>&1"
    fi

    if [[ -f "${cron_file}" ]]; then
        sed -i '/x-ui restart-xray/d' "${cron_file}"
        sed -i '/x-ui watchdog-xray/d' "${cron_file}"
        sed -i '/x-ui watchdog-loop/d' "${cron_file}"
        sed -i '/Auto restart xray daily at 3:30 AM/d' "${cron_file}"
        sed -i '/Xray API health check every minute/d' "${cron_file}"
        sed -i '/Xray API health check every 5 minutes/d' "${cron_file}"
        sed -i '/Xray API health check every 50 seconds/d' "${cron_file}"
        sed -i '/Xray API 每 50 秒健康检测/d' "${cron_file}"
        sed -i '/Xray API 每 40 秒健康检测/d' "${cron_file}"
        sed -i '/Xray API 每 30 秒健康检测/d' "${cron_file}"
    fi
    {
        echo "# Xray API 每 30 秒健康检测"
        echo "${cron_line}"
    } >> "${cron_file}"
    chmod 644 "${cron_file}"

    if [[ -f "${log_file}" ]]; then
        tail -n 50 "${log_file}" > "${log_file}.tmp" && mv "${log_file}.tmp" "${log_file}"
    fi

    if [[ "${distro}" == "alpine" ]]; then
        rc-update add crond default >/dev/null 2>&1 || true
        rc-service crond start >/dev/null 2>&1 || true
    elif [[ "${service_manager}" == "systemd" ]]; then
        systemctl enable --now cron.service >/dev/null 2>&1 || true
    else
        update-rc.d cron defaults >/dev/null 2>&1 || true
        service cron start >/dev/null 2>&1 || true
    fi

    nohup /bin/sh -c 'unset XUI_MAINTENANCE_LOCK_HELD; exec /usr/bin/x-ui watchdog-loop' \
        >/dev/null 2>&1 </dev/null &

    echo -e "${green}Xray API 每 30 秒健康检测配置完成${plain}"
}

deploy_panel() {
    local stage="$1"
    local xray_binary="$2"
    local unit="/etc/init.d/x-ui"
    local template="ui.init"
    local mode=0755
    local was_running=0
    local restored=1
    local path=""
    local -a replaced=()

    case "$service_manager" in
        openrc) template="ui.rc" ;;
        systemd)
            template="ui.service"
            unit="/etc/systemd/system/x-ui.service"
            mode=0644
            ;;
    esac

    # 停服前完成下载和检查。旧程序目录保留到新服务启动成功。
    if ! mkdir -p "$(dirname "$unit")" || ! mkdir "$stage/previous" ||
        ! stage_asset ui.sh "$stage/menu" || ! bash -n "$stage/menu" ||
        ! stage_asset "$template" "$stage/unit" ||
        ! chmod "$mode" "$stage/unit" || ! chmod 0755 "$stage/menu" "$stage/x-ui/x-ui" "$stage/x-ui/bin/$xray_binary"; then
        echo -e "${red}准备管理脚本或服务文件失败，未替换现有版本${plain}"
        return 1
    fi
    for path in /usr/bin/x-ui "$unit"; do
        if [[ -e "$path" || -L "$path" ]]; then
            cp -a --parents "$path" "$stage/previous" || return 1
        fi
    done

    installer_xui_is_running && was_running=1
    service_stop
    if installer_xui_is_running; then
        echo -e "${red}x-ui 主进程停止失败，已中止更新${plain}"
        return 1
    fi
    if ! stop_installed_xray_processes; then
        return 1
    fi
    if [[ -e /usr/local/x-ui || -L /usr/local/x-ui ]]; then
        if ! mv -T /usr/local/x-ui "$stage/previous/panel"; then
            (( was_running )) && service_start
            return 1
        fi
    fi

    export XRAY_VMESS_AEAD_FORCED="false"
    if mv -T "$stage/x-ui" /usr/local/x-ui &&
        replaced+=(/usr/bin/x-ui) && mv -fT "$stage/menu" /usr/bin/x-ui &&
        replaced+=("$unit") && mv -fT "$stage/unit" "$unit" &&
        config_after_install && service_start && sleep 1 && installer_xui_is_running && service_enable; then
        return 0
    fi

    echo -e "${red}部署失败，正在恢复之前的程序和服务文件${plain}"
    if [[ ! -e "$stage/x-ui" ]]; then
        service_stop
        if installer_xui_is_running || ! stop_installed_xray_processes ||
            ! mv -T /usr/local/x-ui "$stage/x-ui"; then
            return 2
        fi
    fi
    if [[ -e "$stage/previous/panel" || -L "$stage/previous/panel" ]]; then
        mv -T "$stage/previous/panel" /usr/local/x-ui || restored=0
    fi
    for path in "${replaced[@]}"; do
        if [[ -e "$stage/previous$path" || -L "$stage/previous$path" ]]; then
            mv -fT "$stage/previous$path" "$path" || restored=0
        else
            rm -f "$path" || restored=0
        fi
    done
    if [[ "$service_manager" == "systemd" ]]; then
        systemctl daemon-reload || restored=0
    fi
    if (( was_running && restored )); then
        service_start && sleep 1 && installer_xui_is_running || restored=0
    fi
    (( restored )) || return 2
    return 1
}

install_x_ui() {
    local arch=""
    local download_url=""
    local xray_binary=""
    local tag_version=""
    local tag_version_numeric=""
    local min_version="2.4.8"
    local staging_dir=""

    cd /usr/local || exit 1

    arch=$(detect_arch) || {
        echo -e "${red}当前架构没有对应的 x-ui 发布包, 退出安装...${plain}"
        exit 1
    }

    case "${arch}" in
        armv5|armv6|armv7) xray_binary="xray-linux-arm32" ;;
        *) xray_binary="xray-linux-${arch}" ;;
    esac
    if [[ $# -eq 0 ]]; then
        tag_version=$(curl -fsSL --retry 3 --proto '=https' --tlsv1.2 \
            "https://api.github.com/repos/MHSanaei/3x-ui/releases/latest" |
            grep '"tag_name":' | sed -E 's/.*"([^\"]+)".*/\1/' | head -n 1)
        if [[ -z "${tag_version}" ]]; then
            echo -e "${red}获取 x-ui 版本失败，请检查网络连接或 GitHub API 状态${plain}"
            exit 1
        fi
    else
        tag_version="$1"
    fi

    [[ "${tag_version}" == v* ]] || tag_version="v${tag_version}"
    tag_version_numeric="${tag_version#v}"
    if ! [[ "${tag_version_numeric}" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || \
        ! version_at_least "${tag_version_numeric}" "${min_version}"; then
        echo -e "${red}请使用不低于 v${min_version} 的有效版本号${plain}"
        exit 1
    fi

    if ! check_install_space /usr/local; then
        exit 1
    fi

    download_url=$(get_download_url "${tag_version}" "${arch}")
    echo -e "${yellow}开始下载并解压 x-ui ${tag_version} (${arch})...${plain}"
    staging_dir=$(mktemp -d /usr/local/x-ui-install.XXXXXX) || {
        echo -e "${red}无法创建临时安装目录，请检查 /usr/local 权限和磁盘空间${plain}"
        exit 1
    }

    # 直接将压缩包流式传给 tar，避免同时占用压缩包和解压目录的磁盘空间。
    curl -fL --retry 3 --proto '=https' --tlsv1.2 "${download_url}" | \
        tar -xzf - -C "${staging_dir}"
    local pipeline_status=("${PIPESTATUS[@]}")
    local curl_status="${pipeline_status[0]:-1}"
    local tar_status="${pipeline_status[1]:-1}"
    if (( curl_status != 0 || tar_status != 0 )); then
        echo -e "${red}下载或解压 x-ui 安装包失败（curl=${curl_status}, tar=${tar_status}）${plain}"
        rm -rf "${staging_dir}"
        exit 1
    fi

    if [[ -d "${staging_dir}/x-ui/app" ]]; then
        if ! cp -a "${staging_dir}/x-ui/app/." "${staging_dir}/x-ui/"; then
            rm -rf "${staging_dir}"
            exit 1
        fi
        rm -rf "${staging_dir}/x-ui/app" "${staging_dir}/x-ui/DockerEntrypoint.sh"
    fi

    if [[ "${arch}" == armv5 || "${arch}" == armv6 || "${arch}" == armv7 ]]; then
        if [[ -f "${staging_dir}/x-ui/bin/xray-linux-${arch}" ]]; then
            mv "${staging_dir}/x-ui/bin/xray-linux-${arch}" "${staging_dir}/x-ui/bin/xray-linux-arm32"
        fi
        if [[ -f "${staging_dir}/x-ui/bin/mtg-linux-${arch}" ]]; then
            mv "${staging_dir}/x-ui/bin/mtg-linux-${arch}" "${staging_dir}/x-ui/bin/mtg-linux-arm"
        fi
    fi

    if [[ ! -x "${staging_dir}/x-ui/x-ui" || ! -f "${staging_dir}/x-ui/bin/${xray_binary}" ]]; then
        echo -e "${red}安装包缺少 x-ui 主程序或 ${xray_binary}${plain}"
        rm -rf "${staging_dir}"
        exit 1
    fi

    local install_lock_fd=""
    local acquired_install_lock=0
    if [[ "${XUI_MAINTENANCE_LOCK_HELD:-0}" != "1" ]]; then
        local flock_bin=""
        flock_bin=$(command -v flock 2>/dev/null || true)
        if [[ -z "${flock_bin}" ]]; then
            echo -e "${red}未找到 flock，无法安全执行安装或更新${plain}"
            rm -rf "${staging_dir}"
            exit 1
        fi
        exec {install_lock_fd}>/run/x-ui-xray-watchdog.lock
        if ! "${flock_bin}" -x "${install_lock_fd}"; then
            echo -e "${red}获取 x-ui 维护锁失败，安装或更新已中止${plain}"
            rm -rf "${staging_dir}"
            exit 1
        fi
        export XUI_MAINTENANCE_LOCK_HELD=1
        acquired_install_lock=1
    fi

    local deploy_status=0
    deploy_panel "$staging_dir" "$xray_binary" || deploy_status=$?
    if (( deploy_status == 2 )); then
        echo -e "${red}未能完整恢复，请检查服务及保留的目录 $staging_dir${plain}"
        exit 1
    fi
    rm -rf "$staging_dir"
    if (( deploy_status != 0 )); then
        echo -e "${red}x-ui 安装或更新失败${plain}"
        exit 1
    fi

    fail2ban-client -x start >/dev/null 2>&1 || true
    rm -f /run/x-ui-xray-watchdog.paused
    date +%s > /run/x-ui-xray-watchdog.cooldown 2>/dev/null || true
    setup_xray_watchdog

    if [[ "${acquired_install_lock}" == "1" ]]; then
        "${flock_bin}" -u "${install_lock_fd}" || true
        exec {install_lock_fd}>&-
        unset XUI_MAINTENANCE_LOCK_HELD
    fi

    echo -e "${green}x-ui ${tag_version} 安装完成, 运行中...${plain}"
    echo -e ""
    echo -e "x-ui 子命令: start / stop / restart / restart-xray / check-xray / watchdog-xray / watchdog-loop / status / settings / update / uninstall"
}

detect_platform
install_base
install_x_ui "$@"
