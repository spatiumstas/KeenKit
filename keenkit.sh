#!/bin/sh
trap cleanup HUP INT TERM EXIT
RED='\033[1;31m'
GREEN='\033[1;32m'
CYAN='\033[0;36m'
NC='\033[0m'
BRANCH="main"
USERNAME="spatiumstas"
USER='root'
REPO="KeenKit"
PAGES_URL="https://$USERNAME.github.io/$REPO"
SCRIPT="keenkit.sh"
TMP_DIR="/tmp"
OPT_DIR="/opt"
CONFIG_FILE="$OPT_DIR/etc/$REPO.conf"
STORAGE_DIR="/storage"
FS_MOUNTED=false
unset UPDATE_FILE
SCRIPT_VERSION="2.10.1"
MIN_RAM_SIZE="256"
MIN_RAM_SIZE_AARCH64="512"
DATE=$(date +%Y-%m-%d_%H-%M)

print_menu() {
  local version_info system_info ndss_info

  printf "\033c"
  printf "${CYAN}"
  cat <<'EOF'
    __ __                __ __ _ __
   / //_/__  ___  ____  / //_/(_) /_
  / ,< / _ \/ _ \/ __ \/ ,<  / / __/
 / /| /  __/  __/ / / / /| |/ / /_
/_/ |_\___/\___/_/ /_/_/ |_/_/\__/

EOF
  version_info=$(rci_request "show/version")
  system_info=$(rci_request "show/system")
  ndss_info=$(rci_request "show/ndss")
  arch="$(get_architecture)"
  printf "${CYAN}Модель:         ${NC}%s\n" "$(get_device "$version_info") ($(get_hw_id "$version_info")) | $(get_fw_version "$version_info") (слот: "$(get_boot_current)")$(get_ndm_storage && printf ' | Single')"
  printf "${CYAN}Процессор:      ${NC}%s\n" "$(get_cpu_model)($arch)$(get_temperatures)"
  if get_bootloader_info=$(get_bootloader_version); [ -n "$get_bootloader_info" ]; then
    printf "${CYAN}Загрузчик:      ${NC}%s\n" "$get_bootloader_info"
  fi
  if get_modem_info=$(get_modem); [ -n "$get_modem_info" ]; then
    printf "${CYAN}Модемы:         ${NC}%s\n" "$get_modem_info"
  fi
  printf "${CYAN}ОЗУ:            ${NC}%s\n" "$(get_ram_usage "$system_info")"
  printf "${CYAN}OPKG:           ${NC}%s\n" "$(get_opkg_storage)"
  printf "${CYAN}Время работы:   ${NC}%s\n" "$(get_uptime "$system_info")"
  if get_repeaters_info=$(get_mws_members); [ -n "$get_repeaters_info" ]; then
    printf "${CYAN}Ретрансляторы:  ${NC}"
    printf "%b\n" "$get_repeaters_info"
  fi
  printf "${CYAN}Версия:         ${NC}%s\n\n" "$SCRIPT_VERSION by ${USERNAME}$(check_update)"
  echo "1. Обновить прошивку из файла"
  echo "2. Бэкап разделов"
  echo "3. Бэкап Entware"
  if get_host "$ndss_info"; then
    echo "4. Заменить раздел"
    echo "5. OTA Update"
    echo "6. Обновить сервисные данные"
  fi
  echo "7. Переключить слот"
  if get_host "$ndss_info" && { [ "$arch" != "mipsel" ] || is_uboot_writable; }; then
    echo "8. KeenBOOT OTA Update"
  fi
  printf "\n77. Change language"
  printf "\n88. Удалить настройки\n"
  echo "99. Обновить скрипт"
  echo "00. Выход"
  echo ""
}

main_menu() {
  while true; do
    print_menu
    if ! read -r -p "Выберите действие: " choice; then
      echo ""
      exit 0
    fi
    echo ""
    choice=$(echo "$choice" | tr -d '\032' | tr -d '[A-Z]')

    if [ -z "$choice" ]; then
      continue
    fi

    case "$choice" in
    1) firmware_manual_update ;;
    2) backup_block ;;
    3) backup_entware ;;
    4) rewrite_block ;;
    5) ota_update ;;
    6) service ;;
    7) switch_boot_slot ;;
    8) ota_update "keenboot" ;;
    00) exit 0 ;;
    77) changeLanguage ;;
    88) settings_delete ;;
    99) script_update ;;
    *)
      echo "Неверный выбор. Попробуйте снова."
      sleep 1
      ;;
    esac
  done
}

print_message() {
  local message="$1"
  local color="${2:-$NC}"
  local border=$(printf '%0.s-' $(seq 1 $((${#message} + 2))))
  printf '%b\n+%s+\n| %s |\n+%s+\n%b\n' "$color" "$border" "$message" "$border" "$NC"
}

print_list_with_highlight() {
  local items="$1"
  local current_model="$2"

  local normalized_current
  normalized_current=$(echo "$current_model" | tr '[:upper:]' '[:lower:]' | sed 's/[_-]/ /g')

  local i=1
  while IFS= read -r item; do
    local normalized_item
    normalized_item=$(echo "$item" | tr '[:upper:]' '[:lower:]' | sed 's/[_-]/ /g')

    if [[ "$normalized_item" == *"$normalized_current"* ]] || \
       [[ "$normalized_current" == *"$normalized_item"* ]]; then
      printf "%d. ${CYAN}%s${NC}\n" "$i" "$item"
    else
      printf "%d. %s\n" "$i" "$item"
    fi
    i=$((i + 1))
  done <<EOF
$items
EOF
}

rci_request() {
  local endpoint="$1"
  curl -s "http://127.0.0.1:79/rci/$endpoint"
}

rci_parse() {
  local body="$1" response

  ensure_jq >&2 || return 1

  case "$body" in
  \{* | \[*) ;;
  *) body=$(jq -cn --arg command "$body" '[{parse: $command}]') || return 1 ;;
  esac

  response=$(curl -fsS -H "Content-Type: application/json" \
    -d "$body" \
    "http://127.0.0.1:79/rci/") || return 1
  if ! printf '%s\n' "$response" | jq -e '
    (type == "object" or type == "array") and
    ([.. | objects | .status? | select(type == "array") | .[]
      | objects | select(.status == "error")] | length == 0)
  ' >/dev/null; then
    printf '%s\n' "$response" >&2
    return 1
  fi
  printf '%s\n' "$response"
}

ensure_jq() {
  if command -v jq >/dev/null 2>&1; then
    return 0
  fi

  packages_checker "jq"
  command -v jq >/dev/null 2>&1
}

json_get_value() {
  local json="$1"
  local query="$2"

  ensure_jq || return 1
  [ -n "$json" ] || return 1

  printf '%s\n' "$json" | jq -r "$query // empty" 2>/dev/null
}

get_ls_usage() {
  local volume_key="$1"
  local volume_label="$2"

  ensure_jq || return 1

  rci_request "ls" | jq -r --arg key "$volume_key" --arg label "$volume_label" '
    first(
      (
        ..
        | objects
        | .[$key]?
        | select(type == "object" and .free? != null and .total? != null)
      ),
      (
        ..
        | objects
        | select(.label? == $label and .free? != null and .total? != null)
      )
    )
    | [(.free // 0), (.total // 0)]
    | @tsv
  ' 2>/dev/null
}

native_fwupdate() {
  local firmware="$1"
  local firmware_rci_path response

  case "$firmware" in
  "$STORAGE_DIR"/*)
    firmware_rci_path="storage:/${firmware#"$STORAGE_DIR"/}"
    ;;
  "$TMP_DIR"/*)
    firmware_rci_path="temp:/${firmware#"$TMP_DIR"/}"
    ;;
  *)
    return 1
    ;;
  esac

  if ! response=$(rci_parse "copy $firmware_rci_path flash:/firmware" 2>&1); then
    return 1
  fi

  echo "$response" | grep -q "update done"
}

check_update() {
  local response
  response=$(curl -s --max-time 1 "https://api.github.com/repos/$USERNAME/$REPO/releases/latest")
  REMOTE_VERSION=$(json_get_value "$response" '.tag_name')
  [ -z "$REMOTE_VERSION" ] && return
  [ "$REMOTE_VERSION" != "$SCRIPT_VERSION" ] && printf " | ${GREEN}Доступно %s${NC}" "$REMOTE_VERSION"
}

get_device() {
  json_get_value "${1:-$(rci_request "show/version")}" '.device'
}

get_fw_version() {
  json_get_value "${1:-$(rci_request "show/version")}" '.title'
}

get_fw_release() {
  json_get_value "${1:-$(rci_request "show/version")}" '.release'
}

get_fw_channel() {
  json_get_value "${1:-$(rci_request "show/version")}" '.sandbox'
}

get_hw_id() {
  json_get_value "${1:-$(rci_request "show/version")}" '.hw_id'
}

get_hw_type() {
  json_get_value "${1:-$(rci_request "show/version")}" '.hw_type'
}

get_timestamp() {
  ensure_jq || return 1
  jq -nr '
    (now * 1000 | floor) as $ms
    | ($ms / 1000 | floor | strftime("%Y-%m-%dT%H-%M-%S")) + "." +
      ("00" + ($ms % 1000 | tostring))[-3:] + "Z"
  '
}

format_uptime_seconds() {
  local uptime=$1
  if [ -z "$uptime" ] || ! echo "$uptime" | grep -qE '^[0-9]+$'; then
    return
  fi
  local days=$((uptime / 86400))
  local hours=$(((uptime % 86400) / 3600))
  local minutes=$(((uptime % 3600) / 60))
  local seconds=$((uptime % 60))

  if [ "$days" -gt 0 ]; then
    printf "%d дн. %02d:%02d:%02d" "$days" "$hours" "$minutes" "$seconds"
  else
    printf "%02d:%02d:%02d" "$hours" "$minutes" "$seconds"
  fi
}

get_uptime() {
  local system_info="${1:-$(rci_request "show/system")}"
  local uptime
  uptime=$(json_get_value "$system_info" '.uptime')
  format_uptime_seconds "$uptime"
}

get_mws_members() {
  local mws_json=$(rci_request "show/mws/member")
  local result=""

  if [ -z "$mws_json" ] || ! echo "$mws_json" | grep -q '^\['; then
    return 0
  fi

  ensure_jq || return 0
  local repeater_data
  repeater_data=$(echo "$mws_json" | jq -r '
    .[] |
    select(.model != null) |
    "\(.model)|" +
    "\(.fw // "null")|" +
    "\(.system.uptime // "0")|" +
    "\(.backhaul.txrate // .backhaul.speed // "0")"' 2>/dev/null)

  if [ -z "$repeater_data" ]; then
    return 0
  fi

  local first=true
  while IFS='|' read -r model fw uptime speed; do
    local output_line=""

    if [ "$fw" != "null" ]; then
      local uptime_formatted=$(format_uptime_seconds "$uptime")
      output_line=$(printf "%s | %s | %s Мбит/с | %s" "$model" "$fw" "$speed" "$uptime_formatted")
    else
      output_line=$(printf "%s | ${RED}Не в сети${NC}" "$model")
    fi

    if [ "$first" = "true" ]; then
      result="${output_line}"
      first=false
    else
      result="${result}\n                ${output_line}"
    fi
  done <<EOF
$repeater_data
EOF

  echo "$result"
}

get_ram_usage() {
  local system_info="${1:-$(rci_request "show/system")}"
  local memory
  local used total

  memory=$(json_get_value "$system_info" '.memory')
  used=${memory%%/*}
  total=${memory#*/}
  printf "%d / %d MB\n" "$((used / 1024))" "$((total / 1024))"
}

format_size() {
  awk -v used="$1" -v total="$2" 'BEGIN {
    mb = 1024 * 1024
    gb = mb * 1024
    total_gb = int(total / gb * 100) / 100
    if (total < gb)
      printf "%d / %d MB", used / mb, total / mb
    else if (used < gb)
      printf "%d MB / %.2f GB", used / mb, total_gb
    else {
      used_gb = int(used / gb * 100) / 100
      printf "%.2f / %.2f GB", used_gb, total_gb
    }
  }'
}

get_opkg_storage() {
  local opkg_label usage free total used

  opkg_label=$(json_get_value "$(rci_request "show/sc/opkg/disk")" '.disk | rtrimstr("/") | rtrimstr(":")')
  [ -n "$opkg_label" ] || return

  usage=$(get_ls_usage "${opkg_label}:" "$opkg_label")
  [ -n "$usage" ] || return

  IFS=$(printf '\t') read -r free total <<EOF
$usage
EOF
  [ -n "$free" ] && [ -n "$total" ] || return

  used=$((total - free))
  echo "$(format_size $used $total)"
}

get_internal_storage_size() {
  local flag="$1"
  local usage free total used

  usage=$(get_ls_usage "storage:" "storage")
  [ -n "$usage" ] || return

  IFS=$(printf '\t') read -r free total <<EOF
$usage
EOF
  if [ -n "$free" ] && [ -n "$total" ]; then
    used=$((total - free))
    if [ "$flag" = "free" ]; then
      echo $((free / 1024 / 1024))
    else
      format_size $used $total
    fi
  fi
}

get_ram_size() {
  local system_info="${1:-$(rci_request "show/system")}"
  local memtotal
  memtotal=$(json_get_value "$system_info" '.memtotal')
  echo "$memtotal" | awk '{print int($1 / 1024)}' 2>/dev/null
}

get_boot_current() {
  cat /proc/dual_image/boot_current 2>/dev/null
}

is_uboot_writable() {
  local uboot_index flags
  uboot_index=$(get_mtd_index_by_name "U-Boot") || return 1
  [ -n "$uboot_index" ] || return 1
  flags=$(cat "/sys/class/mtd/mtd$uboot_index/flags" 2>/dev/null) || return 1
  [ "$flags" = "0x400" ]
}

parse_bootloader_version() {
    local strings="$1" pattern found
    found=$(echo "$strings" | grep -m1 '^Version: (KB-')
    [ -n "$found" ] && {
        echo "KeenBOOT $(echo "$found" | sed -e 's/^Version: (//' -e 's/)$//')"
        return
    }
    for pattern in '^KeenBOOT ' 'U-Boot v' 'U-Boot '; do
        found=$(echo "$strings" | grep -m1 "$pattern")
        [ -n "$found" ] && {
            [ "$pattern" = '^KeenBOOT ' ] &&
                echo "$found" ||
                echo "$found" | sed 's/^.*U-Boot/U-Boot/'
            return
        }
    done
}

get_bootloader_version() {
    local device version offset
    device=/dev/$(awk -F: '/"U-Boot"/{print $1;exit}' /proc/mtd) || return
    version=$(parse_bootloader_version "$(strings "$device" 2>/dev/null)")
    [ -n "$version" ] && {
        echo "$version"
        return
    }

    for offset in $(strings -t d "$device" 2>/dev/null | awk '$2 == "7zXZ" { print $1 - 1 }'); do
        [ "$offset" -gt 0 ] 2>/dev/null || continue
        version=$(parse_bootloader_version "$(dd if="$device" bs="$((offset + 24))" skip=1 2>/dev/null |
            xz -dc --single-stream --format=raw --lzma2=dict=1MiB 2>/dev/null | strings)")
        [ -n "$version" ] && {
            echo "$version"
            return
        }
    done
}

copy_dual_config() {
  local current_slot="$1"
  local new_slot="$2"
  local cfg_slot1 cfg_slot2 src_cfg_slot dst_cfg_slot
  local arch src_dev dst_dev

  cfg_slot1=$(get_mtd_index_by_name "Config_1")
  cfg_slot2=$(get_mtd_index_by_name "Config_2")

  if [ -z "$cfg_slot1" ] || [ -z "$cfg_slot2" ]; then
    print_message "Разделы Config_1/Config_2 не найдены, копирование конфигурации невозможно." "$RED"
    return 1
  fi

  case "$current_slot-$new_slot" in
  1-2)
    src_cfg_slot="$cfg_slot1"
    dst_cfg_slot="$cfg_slot2"
    ;;
  2-1)
    src_cfg_slot="$cfg_slot2"
    dst_cfg_slot="$cfg_slot1"
    ;;
  *)
    return 1
    ;;
  esac

  arch="$(get_architecture)"
  case "$arch" in
  aarch64)
    src_dev="/dev/mtd$src_cfg_slot"
    dst_dev="/dev/mtd$dst_cfg_slot"
    ;;
  mips | mipsel | *)
    src_dev="/dev/mtdblock$src_cfg_slot"
    dst_dev="/dev/mtdblock$dst_cfg_slot"
    ;;
  esac

  print_message "Копирую конфигурацию: Config_$current_slot → Config_$new_slot" "$CYAN"
  run_dd if="$src_dev" of="$dst_dev"
}

change_boot_slot() {
  local new_slot="$1"
  local current_slot="$2"
  local update_mode="$3"

  if [ -z "$new_slot" ] || [ -z "$current_slot" ]; then
    print_message "Неизвестные значения слотов (current: $current_slot, new: $new_slot)" "$RED"
    return 1
  fi

  if ! echo "$new_slot" | grep -qE '^[0-9]+$'; then
    print_message "Некорректный новый слот: $new_slot" "$RED"
    return 1
  fi

  if [ -n "$update_mode" ]; then
    echo 0 >/proc/dual_image/boot_active || return 1
  else
    echo "$new_slot" >/proc/dual_image/boot_active || return 1
  fi
  echo "$current_slot" >/proc/dual_image/boot_backup || true
  echo 0 >/proc/dual_image/boot_fails || true
  echo 0 >/proc/dual_image/commit || true

  return 0
}

switch_boot_slot() {
  local current_slot new_slot
  current_slot="$(get_boot_current)"

  case "$current_slot" in
  1) new_slot=2 ;;
  2) new_slot=1 ;;
  *)
    print_message "Неподдерживаемое значение слота: $current_slot" "$RED"
    exit_function
    ;;
  esac

  read -p "Текущий слот: $current_slot. Сменить на $new_slot? (y/n) " confirm_switch
  confirm_switch=$(echo "$confirm_switch" | tr -d ' \n\r')
  case "$confirm_switch" in
  y | Y) ;;
  *)
    exit_function
    ;;
  esac

  print_message "Переключаю слот $current_slot на $new_slot" "$CYAN"

  if change_boot_slot "$new_slot" "$current_slot"; then
    print_message "Слот успешно переключен на $new_slot. Для применения требуется перезагрузка." "$GREEN"
    read -p "Перезагрузить роутер? (y/n) " reboot_ans
    reboot_ans=$(echo "$reboot_ans" | tr -d ' \n\r')
    case "$reboot_ans" in
    y | Y)
      reboot
      ;;
    *) ;;

    esac
  else
    print_message "Ошибка при переключении слота" "$RED"
  fi

  exit_function
}

get_ndm_storage() {
  strings "/lib/modules/$(uname -r)/ndm_storage.ko" 2>/dev/null | grep -q "Firmware_2"
}

get_architecture() {
  local arch
  arch=$(opkg print-architecture | grep -oE 'mips-3|mipsel-3|aarch64-3' | head -n 1)

  case "$arch" in
  "mips-3") echo "mips" ;;
  "mipsel-3") echo "mipsel" ;;
  "aarch64-3") echo "aarch64" ;;
  *) echo "unknown_arch" ;;
  esac
}

get_radio_temp() {
  json_get_value "${2:-$(rci_request "show/interface")}" ".[\"$1\"].temperature"
}

get_temperatures() {
  local interface_info="$1"

  temp_2=$(get_radio_temp WifiMaster0 "$interface_info")
  temp_5=$(get_radio_temp WifiMaster1 "$interface_info")
  arch=$(get_architecture)
  cpu_str=""
  wifi_str=""

  if [ "$arch" = "aarch64" ]; then
    temp_cpu_raw=$(cat /sys/devices/virtual/thermal/thermal_zone0/temp | tr -d -c '0-9')
    if [ -n "$temp_cpu_raw" ]; then
      cpu_str="CPU: $((temp_cpu_raw / 1000))°C"
    fi
  fi

  if ! echo "$temp_2" | grep -qE '^[0-9]+$'; then
    [ -n "$cpu_str" ] && echo " | $cpu_str"
    return
  fi

  if echo "$temp_5" | grep -qE '^[0-9]+$'; then
    diff=$((temp_5 - temp_2))
    [ $diff -lt 0 ] && diff=$((-diff))
    if [ $diff -lt 3 ]; then
      wifi_str="Wi-Fi: ${temp_5}°C"
    else
      wifi_str="2.4GHz: ${temp_2}°C | 5GHz: ${temp_5}°C"
    fi
  else
    wifi_str="2.4GHz: ${temp_2}°C"
  fi

  [ -n "$cpu_str" ] && wifi_str="$wifi_str | $cpu_str"
  echo " | $wifi_str"
}

get_cpu_model() {
  cpu_list="MT76[0-9A-Za-z]* MT79[0-9A-Za-z]* EN75[0-9A-Za-z]*"
  for pattern in $cpu_list; do
    found=$(strings /lib/libndmMwsController.so 2>/dev/null | grep -oE "$pattern" | head -n 1)
    if [ -n "$found" ]; then
      echo "$found "
      return
    fi
  done
}

get_modem() {
  local interfaces iface modem_line result

  ensure_jq || return 0
  interfaces=$(rci_parse '[{"show":{"sc":{"interface":{"trait":"Mobile"}}}}]' 2>/dev/null | jq -r '
    (if type == "array" then .[0] else . end)
    | (.interface // .show.sc.interface // {})
    | keys[]?
  ' 2>/dev/null)
  [ -n "$interfaces" ] || return

  result=""
  for iface in $interfaces; do
    modem_line=$(rci_request "show/interface/$iface" | jq -r '
      select((.plugged // "") != "no")
      | (
            ([.ati.model, .product, .description, .id, ""] | map(select(. != null and . != "")) | .[0]) as $name
          | (.operator // "") as $operator
          | (.band // "") as $band
          | (.bandwidth // "") as $bandwidth
          | (
              [
                (.carrier // {})
                | to_entries[]?
                | .value
                | select((.active // true) and .band != null)
                | "B\(.band)\(if (.bandwidth // "") != "" then "@\(.bandwidth) МГц" else "" end)"
              ]
              | if length > 0 then
                  join(" + ")
                elif $band != "" then
                  "B\($band)\(if $bandwidth != "" then "@\($bandwidth) МГц" else "" end)"
                else
                  ""
                end
            ) as $carrier
          | $name
            + (if $operator != "" then " | " + $operator else "" end)
            + (if $carrier != "" then " | " + $carrier else "" end)
            + (if (.temperature // "") != "" then " | \(.temperature)°C" else "" end)
        )
    ' 2>/dev/null)
    [ -n "$modem_line" ] || continue

    if [ -n "$result" ]; then
      result="$result\n                $modem_line"
    else
      result="$modem_line"
    fi
  done

  [ -n "$result" ] && echo -e "$result"
}

get_mtd_index_by_name() {
  local name="$1"
  grep -w "$name" /proc/mtd | awk -F: '{print $1}' | grep -oE '[0-9]+'
}

get_mtd_name_by_index() {
  local index="$1"
  case "$index" in
  '' | *[!0-9]*) return 1 ;;
  esac
  printf '%s\n' "$2" | awk -v device="mtd$index:" '
    $1 == device {gsub(/"/, "", $4); print $4; found=1; exit}
    END {exit !found}
  '
}

get_host() {
  [ "$(json_get_value "${1:-$(rci_request "show/ndss")}" '.host')" = "127.0.0.1" ]
}

spinner_start() {
  SPINNER_MSG="$1"
  (
    i=0
    while :; do
      set -- "⠋" "⠙" "⠹" "⠸" "⠼" "⠴" "⠦" "⠧" "⠇" "⠏"
      eval "spin=\${$((i % 10 + 1))}"
      printf '\r\033[K\033[0;37m[%s] %s\033[0m' "$spin" "$SPINNER_MSG"
      i=$((i + 1))
      usleep 100000
    done
  ) &
  SPINNER_PID=$!
}

spinner_stop() {
  local rc=${1:-0}
  if [ -n "$SPINNER_PID" ]; then
    kill "$SPINNER_PID" 2>/dev/null
    wait "$SPINNER_PID" 2>/dev/null
    unset SPINNER_PID
  fi
  if [ $rc -eq 0 ]; then
    printf "\r[✔] %s\n" "$SPINNER_MSG"
  else
    printf "\r[✖] %s\n" "$SPINNER_MSG"
  fi
}

packages_checker() {
  local packages="$1"
  local missing=""
  local installed
  installed=$(opkg list-installed 2>/dev/null)

  for pkg in $packages; do
    if ! echo "$installed" | grep -q "^$pkg "; then
      missing="$missing $pkg"
    fi
  done

  if [ -n "$missing" ]; then
    print_message "Устанавливаем:$missing" "$GREEN"
    opkg update >/dev/null 2>&1
    opkg install $missing
    echo ""
  fi
}

settings_delete() {
  if [ -f "$CONFIG_FILE" ]; then
    rm -f "$CONFIG_FILE"
    print_message "Файл удален: $CONFIG_FILE" "$CYAN"
  fi
  exit_function
}

run_dd() {
  if ! dd "$@"; then
    print_message "Ошибка копирования данных. Воспользуйтесь загрузчиком" "$RED" >&2
    return 1
  fi
}

perform_dd() {
  local input_file="$1"
  local output_file="$2"

  checking_mtd_size "$input_file" "$output_file" || return 1
  sync
  echo 3 >/proc/sys/vm/drop_caches || true
  run_dd if="$input_file" of="$output_file" conv=fsync
}

checking_mtd_size() {
  local input_file="$1"
  local output_file="$2"

  case "$output_file" in
  /dev/mtd*)
    if ! echo "$output_file" | grep -qE '^/dev/mtd(block)?[0-9]+$' ||
       ! { [ -b "$output_file" ] || [ -c "$output_file" ]; }; then
      print_message "Раздел не найден: $output_file" "$RED" >&2
      return 1
    fi
    local mtd_index
    mtd_index=$(echo "$output_file" | grep -oE '[0-9]+$')
    [ -n "$mtd_index" ] || return 1

    local line size_hex part_size file_size
    line=$(grep "^mtd${mtd_index}:" /proc/mtd 2>/dev/null)
    [ -n "$line" ] || return 1

    set -- $line
    size_hex=$2
    echo "$size_hex" | grep -qiE '^[0-9a-f]+$' || return 1
    part_size=$((0x$size_hex))

    [ -f "$input_file" ] && [ -s "$input_file" ] || return 1
    file_size=$(wc -c < "$input_file" 2>/dev/null)
    echo "$file_size" | grep -qE '^[0-9]+$' || return 1

    if [ "$file_size" -gt "$part_size" ]; then
      print_message "Файл больше выбранного раздела. Воспользуйтесь загрузчиком" "$RED"
      return 1
    fi
    ;;
  esac
  return 0
}

read_choice() {
  local prompt="$1" min="$2" max="$3"
  while true; do
    if ! read -r -p "$prompt " choice; then
      echo ""
      exit 0
    fi
    choice=$(printf '%s' "$choice" | tr -d ' \n\r')
    [ "$choice" != "00" ] || return 1
    case "$choice" in
    '' | *[!0-9]*) ;;
    *)
      choice=$(printf '%s' "$choice" | sed 's/^0*//')
      choice=${choice:-0}
      if [ "$choice" -ge "$min" ] 2>/dev/null && [ "$choice" -le "$max" ] 2>/dev/null; then
        return 0
      fi
      ;;
    esac
    print_message "Неверный выбор. Выберите от $min до $max." "$RED"
  done
}

select_drive() {
  local message="$1"
  local media_output parsed_output
  local uuid display_name fstype total_bytes free_bytes used_bytes

  if ! ensure_jq; then
    print_message "Не удалось установить jq" "$RED"
    return 1
  fi

  uuids=""
  index=2
  media_output=$(rci_request "show/media")

  if [ -z "$media_output" ]; then
    print_message "Не удалось получить список накопителей" "$RED"
    return 1
  fi

  echo "0. Временное хранилище (tmp)"
  echo "1. Встроенное хранилище ($(get_internal_storage_size))"

  if ! parsed_output=$(printf '%s\n' "$media_output" | jq -r '
    to_entries[]
    | select(.value.bus != "mtd")
    | .value as $media
    | (($media.manufacturer // "") | if . != "" then . else ($media.product // "") end) as $device_name
    | ($media.partition // [])[]
    | select(.state == "MOUNTED" and ((.fstype // "" | ascii_downcase) != "swap"))
    | [
        (.uuid // ""),
        ((.label // "") | if $device_name != "" then
          $device_name + (if . != "" then " • " + . else "" end)
        elif . != "" then . else "Unknown" end),
        ((.fstype // "") | ascii_upcase),
        (.total // "0"),
        (.free // "0")
      ]
    | @tsv
  ' 2>/dev/null); then
    print_message "Не удалось обработать список накопителей" "$RED"
    return 1
  fi

  while IFS=$(printf '\t') read -r uuid display_name fstype total_bytes free_bytes; do
    [ -z "$uuid" ] && continue
    echo "$total_bytes" | grep -qE '^[0-9]+$' || total_bytes=0
    echo "$free_bytes" | grep -qE '^[0-9]+$' || free_bytes=0
    used_bytes=$((total_bytes - free_bytes))
    [ "$used_bytes" -lt 0 ] && used_bytes=0

    echo "$index. $display_name • ($fstype, $(format_size $used_bytes $total_bytes))"
    if [ -n "$uuids" ]; then
      uuids="$uuids
$uuid"
    else
      uuids="$uuid"
    fi
    index=$((index + 1))
  done <<EOF
$parsed_output
EOF

  exit_main_menu
  read_choice "$message" 0 "$((index - 1))" || return 1
  echo ""
  case "$choice" in
  0) selected_drive="$TMP_DIR" ;;
  1) selected_drive="$STORAGE_DIR" ;;
  *)
    selected_drive=$(printf '%s\n' "$uuids" | sed -n "$((choice - 1))p")
    [ -n "$selected_drive" ] || return 1
    selected_drive="/tmp/mnt/$selected_drive"
    ;;
  esac
}

has_an_external_storage() {
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    if echo "$line" | grep -q "$OPT_DIR"; then
      continue
    fi
    return 0
  done <<EOF
$(mount | grep "/dev/sd")
EOF
  return 1
}

backup_config() {
  if has_an_external_storage; then
    print_message "Обнаружены внешние накопители" "$CYAN"
    read -p "Создать бэкап startup-config? (y/n) " user_input
    user_input=$(echo "$user_input" | tr -d ' \n\r')

    case "$user_input" in
    y | Y)
      echo ""
      select_drive "Выберите накопитель для бэкапа:" || return 1

      if [ -n "$selected_drive" ]; then
        local device_uuid=$(echo "$selected_drive" | awk -F'/' '{print $NF}')
        local folder_path="$device_uuid:/backup$DATE"
        local version_info=$(rci_request "show/version")
        local hw_id=$(get_hw_id "$version_info")
        local channel=$(get_fw_channel "$version_info")
        local release=$(get_fw_release "$version_info")
        local hw_type=$(get_hw_type "$version_info")
        [ -n "$hw_id" ] && [ -n "$channel" ] && [ -n "$release" ] && [ -n "$hw_type" ] || return 1
        local timestamp
        timestamp=$(get_timestamp) || return 1
        local backup_file="$folder_path/${hw_id}_${channel}_${release}_${hw_type}_startup-config_$timestamp.txt"
        mkdir "$selected_drive/backup$DATE" || return 1
        rci_parse "copy startup-config \"$backup_file\"" >/dev/null

        if [ $? -eq 0 ]; then
          print_message "Startup-config сохранен в $backup_file" "$GREEN"
        else
          print_message "Ошибка при сохранении бэкапа" "$RED"
          return 1
        fi
      else
        echo "Бэкап не выполнен, накопитель не выбран."
        return 1
      fi
      ;;
    *)
      echo ""
      ;;
    esac
  fi
}

exit_function() {
  if [ "$FS_MOUNTED" = true ]; then
    umountFS || exit 1
  fi
  ota_cleanup
  echo ""
  if [ ! -t 0 ]; then
    exit 0
  fi
  if ! read -n 1 -s -r -p "Для возврата нажмите любую клавишу..."; then
    echo ""
    exit 0
  fi
  pkill -P $$ 2>/dev/null
  exec "$OPT_DIR/$SCRIPT"
}

exit_main_menu() {
  printf "\n${CYAN}00. Выход в главное меню${NC}\n\n"
}

script_update() {
  packages_checker "curl libcurl"
  local url="https://raw.githubusercontent.com/$USERNAME/$REPO/$BRANCH/$SCRIPT"
  local response
  UPDATE_FILE=$(mktemp "$OPT_DIR/$SCRIPT.XXXXXX") || { exit_function; return 1; }
  if ! response=$(curl -fLsS --connect-timeout 5 --max-time 10 "$url" --output "$UPDATE_FILE" 2>&1) ||
     [ ! -s "$UPDATE_FILE" ]; then
    rm -f "$UPDATE_FILE"
    unset UPDATE_FILE
    print_message "Не удалось загрузить обновление" "$RED"
    [ -z "$response" ] || printf '%s\n' "$response" >&2
    exit_function
    return 1
  fi
  if ! sh -n "$UPDATE_FILE" || ! chmod 755 "$UPDATE_FILE" || ! mv "$UPDATE_FILE" "$OPT_DIR/$SCRIPT"; then
    rm -f "$UPDATE_FILE"
    unset UPDATE_FILE
    print_message "Не удалось установить обновление" "$RED"
    exit_function
    return 1
  fi
  unset UPDATE_FILE
  print_message "Скрипт успешно обновлён" "$GREEN"
  sleep 1
  exec "$OPT_DIR/$SCRIPT"
}

mountFS() {
  [ "$FS_MOUNTED" != true ] || return 0
  mount -t tmpfs tmpfs /tmp || return 1
  FS_MOUNTED=true
  print_message "LockFS: true"
}

umountFS() {
  sleep 1
  umount /tmp || return 1
  unset FS_MOUNTED
  print_message "UnlockFS: true"
}

get_ota_domain() {
  local domain="" confirm
  if [ "${1:-}" != "new" ] && [ -f "$CONFIG_FILE" ]; then
    domain=$(sed -n 's/^domain="\(.*\)"$/\1/p' "$CONFIG_FILE" | head -n 1)
  fi
  if [ -z "$domain" ]; then
    if [ "${1:-}" = "new" ]; then
      if ! read -r -p "Изменить домен? (y/n) " confirm; then
        return 1
      fi
      case "$confirm" in
      y | Y) ;;
      *) return 1 ;;
      esac
    fi
    if ! read -r -p "Введите домен: " domain; then
      return 1
    fi
  fi

  domain=$(printf '%s' "$domain" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s|/*$||')
  if [ -z "$domain" ]; then
    print_message "Домен не указан" "$RED" >&2
    return 1
  fi
  printf '%s\n' "$domain"
}

save_ota_domain() {
  local domain="$1" saved_domain=""
  if [ -f "$CONFIG_FILE" ]; then
    IFS= read -r saved_domain < "$CONFIG_FILE"
  fi
  [ "$saved_domain" != "domain=\"$domain\"" ] || return 0

  if mkdir -p "${CONFIG_FILE%/*}" &&
    printf 'domain="%s"\n' "$domain" > "$CONFIG_FILE"; then
    print_message "Домен сохранён в $CONFIG_FILE" "$GREEN"
  else
    print_message "Не удалось сохранить домен в $CONFIG_FILE" "$RED"
    return 1
  fi
}

ota_request() {
  local url="$1"
  shift
  if ! curl -fLsS --basic --connect-timeout 10 \
    --max-time 15 "$url" "$@"; then
    print_message "Не удалось загрузить: $url" "$RED" >&2
    return 1
  fi
}

ota_cleanup() {
  if [ -n "$progress_pid" ]; then
    kill "$progress_pid" 2>/dev/null
    wait "$progress_pid" 2>/dev/null
    unset progress_pid
  fi
  if [ -n "$DOWNLOAD_PATH" ] && [ -n "$FILE" ]; then
    rm -f "$DOWNLOAD_PATH/$FILE" "$DOWNLOAD_PATH/md5sum"
    rmdir "$DOWNLOAD_PATH"
  fi
  unset DOWNLOAD_PATH FILE
}

uboot_write_aarch64() {
  local image="$1" module="$TMP_DIR/mtd_rw_all.ko" writer="$TMP_DIR/keenboot_writer" rc
  local base="$PAGES_URL/files/keenboot/modules" file
  for file in mtd_rw_all.ko keenboot_writer; do
    if ! ota_request "$base/$file" -o "$TMP_DIR/$file"; then
      rm -f "$module" "$writer"
      return 1
    fi
    if [ ! -s "$TMP_DIR/$file" ]; then
      print_message "Файл пуст или не был загружен: $base/$file" "$RED"
      rm -f "$module" "$writer"
      return 1
    fi
  done
  chmod +x "$writer" || return 1
  rmmod mtd2_unlock 2>/dev/null || true
  rmmod mtd_rw_all 2>/dev/null || true
  insmod "$module" || return 1
  "$writer" WRITE "$image"
  rc=$?
  rmmod mtd_rw_all 2>/dev/null || true
  rm -f "$module" "$writer"
  return "$rc"
}

show_progress() {
  local total_size="$1"
  local downloaded=0
  local progress=0
  local file_path="$2"
  local stop_requested=false final_update
  trap 'stop_requested=true' TERM

  while [ "$downloaded" -lt "$total_size" ]; do
    final_update="$stop_requested"
    if [ -f "$file_path" ]; then
      downloaded=$(ls -l "$file_path" | awk '{print $5}')
      progress=$((downloaded * 100 / total_size))
      printf '\rЗагрузка %s... (%d%%)' "$file_path" "$progress"
    fi
    [ "$final_update" = true ] && break
    sleep 1
  done
  printf "\n"
}

ota_update() {
  get_host || return 1
  local ota_mode="${1:-firmware}" arch domain ota_path osvault file_url md5_url download_root
  packages_checker "curl findutils libcurl"
  if [ "$ota_mode" = "keenboot" ]; then
    arch=$(get_architecture)
    [ "$arch" != "mipsel" ] || is_uboot_writable || return 1
    packages_checker "xz"
    ota_path="/files/keenboot/$arch"
  else
    ota_path="/osvault"
  fi
  domain=$(get_ota_domain) || { exit_function; return 1; }
  while true; do
    osvault="$domain$ota_path"
    if REQUEST=$(ota_request "$osvault"); then
      DIRS=$(echo "$REQUEST" | grep -o 'href="[^"]*"' | cut -d'"' -f2 | grep -E '^[^/?#]+/$' | grep -vE '^\.\.?/$' | sed 's|/$||' | sed 's|%20| |g')
      [ -z "$DIRS" ] || break
      print_message "Не найдены каталоги OTA: $osvault" "$RED"
    fi
    domain=$(get_ota_domain new) || { exit_function; return 1; }
  done
  save_ota_domain "$domain"

  local current_device_model=$(get_device)
  print_list_with_highlight "$DIRS" "$current_device_model"
  exit_main_menu
  dir_count=$(echo "$DIRS" | wc -l)
  read_choice "Выберите папку (от 1 до $dir_count):" 1 "$dir_count" || return 1
  DIR=$(echo "$DIRS" | sed -n "${choice}p")
  DIR_ENCODED=$(echo "$DIR" | sed 's/ /%20/g')

  REQUEST=$(ota_request "$osvault/$DIR_ENCODED/") || { exit_function; return 1; }
  BIN_FILES=$(echo "$REQUEST" | grep -o 'href="[^"]*"' | cut -d'"' -f2 | grep '\.bin$' | sed 's|%20| |g')

  if [ -z "$BIN_FILES" ]; then
    print_message "В директории $osvault/$DIR_ENCODED/ нет файлов." "$RED"
    exit_function
  else
    printf '\nВерсии для %s:\n' "$DIR"
    print_list_with_highlight "$BIN_FILES" "$current_device_model"
    exit_main_menu
    file_count=$(echo "$BIN_FILES" | wc -l)
    read_choice "Выберите версию (от 1 до $file_count):" 1 "$file_count" || return 1
    FILE=$(echo "$BIN_FILES" | sed -n "${choice}p")
    FILE_ENCODED=$(echo "$FILE" | sed 's/ /%20/g')

    if [ -z "$FILE" ]; then
      print_message "Файл не выбран" "$RED"
      exit_function
    fi
    case "$FILE" in
    */*)
      print_message "Недопустимое имя файла OTA" "$RED"
      return 1
      ;;
    esac
    file_url="$osvault/$DIR_ENCODED/$FILE_ENCODED"
    md5_url="$osvault/$DIR_ENCODED/md5sum"
    total_size=$(ota_request "$file_url" -I | grep -i content-length | tail -n 1 | awk '{print $2}' | tr -d '\r')
    if ! echo "$total_size" | grep -qE '^[0-9]+$' || [ "$total_size" -le 0 ]; then
      print_message "Не удалось определить размер файла: $file_url" "$RED"
      exit_function
    fi
    total_size_mb=$((total_size / 1024 / 1024))
    free_space_mb=$(get_internal_storage_size free)
    if [ -n "$free_space_mb" ] && [ "$free_space_mb" -ge "$total_size_mb" ]; then
      download_root="$STORAGE_DIR"
      use_mount=true
    else
      download_root="$TMP_DIR"
      use_mount=false
    fi
    DOWNLOAD_PATH=$(mktemp -d "$download_root/keenkit.XXXXXX") || return 1
    echo ""
    show_progress "$total_size" "$DOWNLOAD_PATH/$FILE" &
    progress_pid=$!
    if ! ota_request "$file_url" --max-time 0 --speed-time 30 --output "$DOWNLOAD_PATH/$FILE"; then
      kill "$progress_pid" 2>/dev/null
      wait "$progress_pid" 2>/dev/null
      rm -f "$DOWNLOAD_PATH/$FILE"
      exit_function
      return 1
    fi
    kill "$progress_pid" 2>/dev/null
    wait "$progress_pid" 2>/dev/null
    unset progress_pid
    if [ ! -s "$DOWNLOAD_PATH/$FILE" ]; then
      print_message "Файл пуст или не был загружен: $file_url" "$RED"
      exit_function
      return 1
    fi

    if ! ota_request "$md5_url" --output "$DOWNLOAD_PATH/md5sum"; then
      rm -f "$DOWNLOAD_PATH/$FILE" "$DOWNLOAD_PATH/md5sum"
      exit_function
      return 1
    fi
    MD5SUM_REMOTE=$(grep "$FILE" "$DOWNLOAD_PATH/md5sum" | awk '{print $1}' | tr '[:upper:]' '[:lower:]')
    MD5SUM_LOCAL=$(md5sum "$DOWNLOAD_PATH/$FILE" | awk '{print $1}' | tr '[:upper:]' '[:lower:]')
    if [ "$MD5SUM_REMOTE" != "$MD5SUM_LOCAL" ]; then
      printf "${RED}MD5 хеш не совпадает.${NC}\n"
      echo "Ожидаемый: $MD5SUM_REMOTE"
      echo "Фактический: $MD5SUM_LOCAL"
      rm -f "$DOWNLOAD_PATH/$FILE"
      rm -f "$DOWNLOAD_PATH/md5sum"
      exit_function
    fi
    if [ "$ota_mode" = "keenboot" ]; then
      print_message "Внимание! Обновление загрузчика опасная процедура, может привести к неработоспособности устройства!" "$RED"
    fi
    printf "${GREEN}MD5 хеш совпадает${NC}\n\n"
    read -p "$(printf "Выбран ${GREEN}%s${NC} для обновления, всё верно? (y/n) " "$FILE")" CONFIRM
    case "$CONFIRM" in
    y | Y)
      if [ "$ota_mode" = "keenboot" ]; then
        if [ "$arch" = "aarch64" ]; then
          uboot_write_aarch64 "$DOWNLOAD_PATH/$FILE"
        else
          ubootSlot=$(get_mtd_index_by_name "U-Boot")
          perform_dd "$DOWNLOAD_PATH/$FILE" "/dev/mtdblock$ubootSlot"
        fi
        update_rc=$?
      else
        update_firmware_block "$DOWNLOAD_PATH/$FILE" "$use_mount"
        update_rc=$?
      fi
      ;;
    *)
      if [ "$CONFIRM" != "n" ] && [ "$CONFIRM" != "N" ]; then
        print_message "Неверный выбор" "$RED"
      fi
      ;;
    esac

    ota_cleanup

    if [ "$CONFIRM" = "y" ] || [ "$CONFIRM" = "Y" ]; then
      if [ "$update_rc" -eq 2 ]; then
        exit 0
      fi
      if [ "$update_rc" -ne 2 ]; then
        if [ "$update_rc" -ne 0 ]; then
          exit_function
        fi
        if [ "$ota_mode" = "keenboot" ]; then
          print_message "Загрузчик успешно обновлён" "$GREEN"
          exit_function
        else
          print_message "Успешно обновлено. Перезагрузка устройства..." "$GREEN"
          sleep 1
          reboot
        fi
      fi
    else
      exit_function
    fi
  fi
}

update_firmware_legacy() {
  local firmware="$1"
  local use_mount="$2"
  local wrote_partition=false
  if [ "$use_mount" = true ] || [[ "$firmware" == *"$STORAGE_DIR"* ]]; then
    mountFS || return 1
  fi

  for partition in Firmware Firmware_1 Firmware_2; do
    if [ "$partition" = "Firmware_2" ] && (get_ndm_storage || [ "$(get_boot_current)" = "1" ]); then
      continue
    fi
    mtd_index=$(get_mtd_index_by_name "$partition")
    [ -z "$mtd_index" ] && continue

    echo "Обновляю $partition..."
    if ! perform_dd "$firmware" "/dev/mtdblock$mtd_index"; then
      [ "$FS_MOUNTED" != true ] || umountFS
      return 1
    fi
    wrote_partition=true
    echo ""
  done

  if [ "$use_mount" = true ] || [[ "$firmware" == *"$STORAGE_DIR"* ]]; then
    umountFS || return 1
  fi
  if [ "$wrote_partition" != true ]; then
    print_message "Разделы прошивки не найдены" "$RED"
    return 1
  fi
}

update_firmware_dual() {
  local firmware="$1"
  local use_mount="$2"
  local current_slot new_slot
  local fw_slot1 fw_slot2
  local target_fw_slot

  current_slot="$(get_boot_current)"
  if ! echo "$current_slot" | grep -qE '^[12]$'; then
    print_message "Не удалось определить текущий слот: $current_slot. Использую стандартный режим обновления." "$RED"
    update_firmware_legacy "$firmware" "$use_mount"
    return
  fi

  fw_slot1=$(get_mtd_index_by_name "Firmware_1")
  fw_slot2=$(get_mtd_index_by_name "Firmware_2")
  case "$current_slot" in
  1)
    new_slot=2
    target_fw_slot="$fw_slot2"
    ;;
  2)
    new_slot=1
    target_fw_slot="$fw_slot1"
    ;;
  esac

  print_message "Текущий слот: $current_slot. Записываю прошивку в слот: $new_slot" "$CYAN"
  if native_fwupdate "$firmware"; then
    print_message "Прошивка успешно обновлена. Перезагрузка устройства..." "$GREEN"
    return 2
  fi
  [ -n "$target_fw_slot" ] || return 1
  perform_dd "$firmware" "/dev/mtdblock$target_fw_slot" || return 1

  if ! copy_dual_config "$current_slot" "$new_slot"; then
    print_message "Ошибка при копировании конфигурации, слот не будет переключён на $new_slot." "$RED"
    return 1
  fi

  print_message "Переключаюсь на $new_slot слот" "$CYAN"
  if ! change_boot_slot "$new_slot" "$current_slot" "update_mode"; then
    print_message "Ошибка при переключении слота на $new_slot." "$RED"
    return 1
  fi
}

update_firmware_block() {
  local firmware="$1"
  local use_mount="$2"
  local arch
  arch="$(get_architecture)"

  if [ "$arch" = "aarch64" ]; then
    local ram_size=$(get_ram_size)
    if [ "$ram_size" -lt "$MIN_RAM_SIZE_AARCH64" ]; then
      print_message "Мало оперативной памяти ($ram_size MB)" "$RED"
      read -p "Рекомендуется обновление через загрузчик. Продолжить? (y/n) " confirm
      confirm=$(echo "$confirm" | tr -d ' \n\r')
      case "$confirm" in
      y | Y) ;;
      *) exit_function; return 1 ;;
      esac
    fi
  fi

  backup_config || return 1
  if get_ndm_storage; then
    update_firmware_legacy "$firmware" "$use_mount"
  else
    update_firmware_dual "$firmware" "$use_mount"
  fi
}

find_files() {
  local search_path="$1"
  local min_size="$2"
  set -- "$search_path" -name '*.bin' -size +"$min_size"
  if [ "$search_path" = "$TMP_DIR" ]; then
    set -- "$@" -not -path '*/mnt/*'
  fi
  find "$@"
}

firmware_manual_update() {
  packages_checker "findutils"
  ram_size=$(get_ram_size)

  if [ "$ram_size" -lt $MIN_RAM_SIZE ]; then
    print_message "Обновление возможно только со встроенного накопителя Entware" "$CYAN"
    selected_drive="$STORAGE_DIR"
    use_mount=true
  else
    select_drive "Выберите накопитель с размещённым файлом обновления:" || return 1
    use_mount=false
  fi

  files=$(find_files "$selected_drive" "1M")
  count=$(echo "$files" | wc -l)

  if [ -z "$files" ]; then
    print_message "Файл обновления не найден на накопителе" "$RED"
    exit_function
  fi

  echo "$files" | sed "s|$selected_drive/||" | awk '{print NR".", $0}'
  exit_main_menu
  read_choice "Выберите файл обновления (от 1 до $count):" 1 "$count" || return 1

  Firmware=$(echo "$files" | awk -v number="$choice" 'NR == number')
  FirmwareName=$(basename "$Firmware")
  echo ""
  read -p "$(printf "Выбран ${GREEN}%s${NC} для обновления, всё верно? (y/n) " "$FirmwareName")" item_rc1
  item_rc1=$(echo "$item_rc1" | tr -d ' \n\r')
  case "$item_rc1" in
  y | Y)
    update_firmware_block "$Firmware" "$use_mount"
    update_rc=$?
    if [ "$update_rc" -eq 2 ]; then
      exit 0
    fi
    if [ "$update_rc" -ne 0 ]; then
      exit_function
    fi
    print_message "Прошивка успешно обновлена" "$GREEN"
    printf "${NC}"
    read -p "Удалить файл обновления? (y/n) " item_rc2
    item_rc2=$(echo "$item_rc2" | tr -d ' \n\r')
    case "$item_rc2" in
    y | Y)
      rm "$Firmware"
      sleep 2
      ;;
    n | N)
      echo ""
      ;;
    *) ;;
    esac
    print_message "Перезагрузка устройства..." "${CYAN}"
    sleep 1
    reboot
    ;;
  esac
}

backup_block() {
  select_drive "Выберите накопитель для бэкапа:" || return 1
  mtd_output=$(cat /proc/mtd)
  printf "\n${GREEN}Доступные разделы:${NC}\n"
  echo "$mtd_output" | awk 'NR>1 {print $0}'
  printf "99. Бэкап всех разделов${NC}\n"
  exit_main_menu
  folder_path="$selected_drive/backup$DATE"
  read -r -p "Укажите номер(а) раздела(ов) разделив пробелами: " choice || return 1
  echo ""
  choice=$(echo "$choice" | tr -d '\n\r')

  if [ "$choice" = "00" ]; then
    return 0
  fi

  error_occurred=0
  non_existent_parts=""
  valid_parts=0

  if [ "$choice" = "99" ]; then
    for i in $(printf '%s\n' "$mtd_output" | awk -F: '/^mtd[0-9]+:/ {sub(/^mtd/, "", $1); print $1}'); do
      mtd_name=$(get_mtd_name_by_index "$i" "$mtd_output") || return 1
      if [ $valid_parts -eq 0 ]; then
        mkdir "$folder_path" || return 1
        valid_parts=1
      fi

      spinner_start "Копирую mtd$i.$mtd_name.bin"
      if cat "/dev/mtdblock$i" >"$folder_path/mtd$i.$mtd_name.bin"; then
        spinner_stop 0
      else
        spinner_stop 1
        error_occurred=1
        break
      fi
    done
  else
    for part in $choice; do
      if ! selected_mtd=$(get_mtd_name_by_index "$part" "$mtd_output"); then
        non_existent_parts="$non_existent_parts $part"
        continue
      fi

      if [ $valid_parts -eq 0 ]; then
        mkdir "$folder_path" || return 1
        valid_parts=1
      fi

      spinner_start "Копирую mtd$part.$selected_mtd.bin"
      if dd if="/dev/mtd$part" of="$folder_path/mtd$part.$selected_mtd.bin" >/dev/null 2>&1; then
        spinner_stop 0
      else
        spinner_stop 1
        error_occurred=1
      fi
    done
  fi

  if [ -n "$non_existent_parts" ]; then
    print_message "Ошибка: Раздела${non_existent_parts} не существует!" "$RED"
    error_occurred=1
  fi

  if [ "$error_occurred" -eq 0 ] && [ $valid_parts -eq 1 ]; then
    print_message "Успешно сохранено в $folder_path" "$GREEN"
  else
    print_message "Ошибка при сохранении." "$RED"
  fi
  exit_function
}

backup_entware() {
  packages_checker "tar libacl"
  select_drive "Выберите накопитель:" || return 1
  backup_file="$selected_drive/$(get_architecture)_entware_backup_$DATE.tar.gz"
  spinner_start "Выполняю копирование"
  tar_output=$(tar cvzf "$backup_file" -C "$OPT_DIR" --exclude="$(basename "$backup_file")" . 2>&1)
  rc=$?

  log_operation=$(echo "$tar_output" | tail -n 2)
  if [ "$rc" -eq 1 ] && tar tzf "$backup_file" >/dev/null; then
    rc=0
  fi
  if [ "$rc" -ne 0 ]; then
    spinner_stop 1
    print_message "Ошибка при создании бэкапа:" "$RED"
    echo "$log_operation"
  else
    spinner_stop 0
    print_message "Бэкап успешно сохранен в $backup_file" "$GREEN"
  fi
  exit_function
}

rewrite_block() {
  get_host || return 1
  select_drive "Выберите накопитель с размещённым файлом:" || return 1
  files=$(find_files "$selected_drive" "60k")
  count=$(echo "$files" | wc -l)
  if [ -z "$files" ]; then
    print_message "Файл для замены не найден в выбранном хранилище" "$RED"
    exit_function
  fi
  echo "Найдены файлы:"
  echo "$files" | sed "s|$selected_drive/||" | awk '{print NR".", $0}'
  exit_main_menu
  read_choice "Выберите файл для замены:" 1 "$count" || return 1

  mtdFile=$(echo "$files" | awk -v number="$choice" 'NR == number')
  mtdName=$(basename "$mtdFile")
  echo ""
  mtd_output=$(cat /proc/mtd)
  echo "$mtd_output" | awk 'NR>1 {print $0}'
  exit_main_menu
  read -r -p "Укажите номер(а) раздела(ов) разделив пробелами: " choice || return 1
  choice=$(echo "$choice" | tr -d '\n\r')

  if [ "$choice" = "00" ]; then
    return 0
  fi

  error_occurred=0
  non_existent_parts=""
  arch="$(get_architecture)"

  for part in $choice; do
    if ! selected_mtd=$(get_mtd_name_by_index "$part" "$mtd_output"); then
      non_existent_parts="$non_existent_parts $part"
      continue
    fi

    if [ "$selected_mtd" = "U-Boot" ]; then
      print_message "Внимание! Перезапись загрузчика опасная процедура, может привести к неработоспособности устройства!" "$RED"
    fi

    echo ""
    read -r -p "$(printf "Перезаписать раздел ${CYAN}mtd%s.%s${NC} вашим ${GREEN}%s${NC}? (y/n) " "$part" "$selected_mtd" "$mtdName")" item_rc1
    item_rc1=$(echo "$item_rc1" | tr -d ' \n\r')
    case "$item_rc1" in
    y | Y)
      if [[ "$mtdFile" == *"$STORAGE_DIR"* ]]; then
        mountFS || return 1
      fi

      if [ "$selected_mtd" = "U-Boot" ] && [ "$arch" = "aarch64" ]; then
        if uboot_write_aarch64 "$mtdFile"; then
          print_message "Раздел успешно перезаписан" "$GREEN"
        else
          print_message "Ошибка при перезаписи U-Boot" "$RED"
          error_occurred=1
        fi
      else
        if perform_dd "$mtdFile" "/dev/mtdblock$part"; then
          print_message "Раздел успешно перезаписан" "$GREEN"
        else
          print_message "Ошибка при перезаписи раздела" "$RED"
          error_occurred=1
        fi
      fi

      if [[ "$mtdFile" == *"$STORAGE_DIR"* ]]; then
        umountFS || return 1
      fi
      ;;
    n | N)
      echo ""
      ;;
    *) ;;
    esac
  done

  if [ -n "$non_existent_parts" ]; then
    print_message "Ошибка: Раздела${non_existent_parts} не существует!" "$RED"
    error_occurred=1
  fi

  if [ "$error_occurred" -eq 0 ]; then
    read -r -p "Перезагрузить роутер? (y/n) " item_rc2
    item_rc2=$(echo "$item_rc2" | tr -d ' \n\r')
    case "$item_rc2" in
    y | Y)
      reboot
      ;;
    n | N)
      echo ""
      ;;
    *) ;;
    esac
  fi
  exit_function
}

prepare_service_data() (
  local input_file="$1" target="${2:-}" work_dir name offset length original new_value
  local chars random_length random_value date_code suffix output_file
  export LC_ALL=C
  case "$target" in
  '' | servicetag | sernumb | servicepass | country) ;;
  *) return 1 ;;
  esac
  [ -f "$input_file" ] && [ -s "$input_file" ] || return 1
  work_dir=$(mktemp -d "${input_file%/*}/service.XXXXXX") || return 1
  trap 'rm -f "$work_dir/bytes" "$work_dir/fields" "$work_dir/image" "$work_dir/servicetag" "$work_dir/sernumb" "$work_dir/servicepass" "$work_dir/country"; rmdir "$work_dir"' EXIT
  trap 'exit 1' HUP INT TERM

  od -v -b "$input_file" > "$work_dir/bytes" || return 1
  awk -v target="$target" '
    function fail(message) {print message > "/dev/stderr"; bad=1; exit 1}
    BEGIN {OFS="\t"; offset=-1}
    {
      for (i=2; i<=NF; i++) {
        offset++
        byte=substr($i, 1, 1)*64 + substr($i, 2, 1)*8 + substr($i, 3, 1)
        if (active) {
          if (byte == 0) {
            size=length(value)
            if (!size || (name == "country" && size != 2) ||
                (name == "sernumb" && size < 4) ||
                (name in sizes && sizes[name] != size))
              fail("Invalid service field length: " name)
            print name, start, size, value
            sizes[name]=size
            found=1
            active=0
            tail=""
          } else {
            if (byte < 32 || byte > 126) fail("Invalid service field: " name)
            value=value sprintf("%c", byte)
          }
        } else {
          if (byte < 32 || byte > 126) {tail=""; continue}
          tail=tail sprintf("%c", byte)
          if (length(tail) > 12) tail=substr(tail, length(tail)-11)
          if (match(tail, /(servicetag|sernumb|servicepass|country)=$/)) {
            name=substr(tail, RSTART, RLENGTH-1)
            if (target == "" || target == name) {
              active=1
              start=offset+1
              value=""
            }
          }
        }
      }
    }
    END {
      if (bad) exit 1
      if (active) fail("Unterminated service field: " name)
      if (!found) fail("Service fields not found")
    }
  ' "$work_dir/bytes" > "$work_dir/fields" || return 1
  cp "$input_file" "$work_dir/image" || return 1
  while IFS=$(printf '\t') read -r name offset length original; do
    if [ "$name" = country ] && [ "$original" = EA ]; then
      continue
    fi
    if [ -f "$work_dir/$name" ]; then
      new_value=$(cat "$work_dir/$name") || return 1
    else
      case "$name" in
      country) new_value=EA ;;
      *)
        chars='0-9'
        random_length="$length"
        [ "$name" != servicepass ] || chars='A-Za-z0-9'
        [ "$name" != sernumb ] || random_length=4
        random_value=$(tr -dc "$chars" </dev/urandom | head -c "$random_length") || return 1
        [ "${#random_value}" -eq "$random_length" ] || return 1
        new_value="$random_value"
        if [ "$name" = sernumb ]; then
          new_value="$original"
          date_code=$(date +%Y:%y%V) || return 1
          case "$date_code" in
          1970:*) ;;
          [0-9][0-9][0-9][0-9]:[0-9][0-9][0-9][0-9])
            if [ "$length" -ge 5 ]; then
              new_value="$(printf '%s' "$original" | cut -c1)${date_code#*:}$(printf '%s' "$original" | cut -c6-)"
            fi
            ;;
          *) return 1 ;;
          esac
          new_value="${new_value%????}$random_value"
        fi
        ;;
      esac
      printf '%s' "$new_value" > "$work_dir/$name" || return 1
    fi
    [ "${#new_value}" -eq "$length" ] || return 1
    printf '%s' "$new_value" | dd of="$work_dir/image" bs=1 seek="$offset" conv=notrunc 2>/dev/null || return 1
  done < "$work_dir/fields"
  [ "$(wc -c < "$input_file")" -eq "$(wc -c < "$work_dir/image")" ] || return 1
  suffix="${target:-new}"
  [ ! -f "$work_dir/servicetag" ] || suffix=$(tail -c 4 "$work_dir/servicetag") || return 1
  output_file="${input_file%.bin}_$suffix.bin"
  mv "$work_dir/image" "$output_file" || return 1
  for name in servicetag sernumb servicepass country; do
    if [ -f "$work_dir/$name" ]; then
      printf '%s заменён на %s\n' "$name" "$(cat "$work_dir/$name")" >&2
    fi
  done
  printf '%s\n' "$output_file"
)

service() {
  get_host || return 1
  folder_path="$OPT_DIR/backup$DATE"
  target_flag=$1

  mkdir -p "$folder_path" || { exit_function; return 1; }
  mtdSlot=$(get_mtd_index_by_name "U-Config")
  mtdSlot_res=$(get_mtd_index_by_name "U-Config_res")
  if [ -n "$mtdSlot" ]; then
    if perform_dd "/dev/mtd$mtdSlot" "$folder_path/U-Config.bin"; then
      print_message "Бэкап текущего U-Config сохранён в $folder_path" "$GREEN"
    else
      print_message "Ошибка при создании бэкапа U-Config" "$RED"
      exit_function
      return 1
    fi
  else
    print_message "Раздел U-Config не найден" "$RED"
    exit_function
    return 1
  fi

  if mtdFile=$(prepare_service_data "$folder_path/U-Config.bin" "$target_flag"); then
    print_message "Новые сервисные данные сохранены в $mtdFile" "$GREEN"
  else
    print_message "Не удалось подготовить новые сервисные данные" "$RED"
    exit_function
    return 1
  fi
  read -p "Продолжить замену? (y/n) " item_rc1
  item_rc1=$(echo "$item_rc1" | tr -d ' \n\r')
  case "$item_rc1" in
  y | Y)
    echo ""
    printf "${CYAN}Перезаписываю раздел...${NC}\n"
    perform_dd "$mtdFile" "/dev/mtdblock$mtdSlot" || { exit_function; return 1; }
    if [ -n "$mtdSlot_res" ]; then
      echo ""
      printf "${CYAN}Найден второй раздел, перезаписываю...${NC}\n"
      perform_dd "$mtdFile" "/dev/mtdblock$mtdSlot_res" || { exit_function; return 1; }
    fi
    print_message "Сервисные данные успешно заменены" "$GREEN"
    ;;
  esac
  read -p "Перезагрузить роутер? (y/n) " item_rc2
  item_rc2=$(echo "$item_rc2" | tr -d ' \n\r')
  case "$item_rc2" in
  y | Y)
    echo ""
    reboot
    ;;
  n | N)
    echo ""
    ;;
  *) ;;
  esac
  exit_function
}

changeLanguage() {
  if [ "$BRANCH" = "main" ]; then
    BRANCH_NEW="main-english"
  else
    BRANCH_NEW="main"
  fi
  print_message "Switching..." "$CYAN"
  if curl -fL -s "https://raw.githubusercontent.com/$USERNAME/$REPO/${BRANCH_NEW}/install.sh" --output /tmp/install.sh &&
    [ -s /tmp/install.sh ]; then
    exec sh /tmp/install.sh
  else
    print_message "Error switching" "$RED"
    exit_function
  fi
}

cleanup() {
  rc=$?
  [ -z "$UPDATE_FILE" ] || rm -f "$UPDATE_FILE"
  if [ "$FS_MOUNTED" = true ]; then
    umountFS || rc=1
  fi
  ota_cleanup
  if [ -n "$SPINNER_PID" ]; then
    kill "$SPINNER_PID" 2>/dev/null
    wait "$SPINNER_PID" 2>/dev/null
    printf "\r\n"
    unset SPINNER_PID
  fi
  pkill -P $$ 2>/dev/null
  exit "$rc"
}

if [ "$1" = "script_update" ]; then
  script_update
else
  main_menu
fi