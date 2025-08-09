#!/usr/bin/env bash
# write-lintel.sh — запись образов Lintel на USB с GUI (yad)

set -euo pipefail

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]:-$0}")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
WORKDIR="$SCRIPT_DIR"

# ---------- helpers ----------
need_tool() {
  command -v "$1" >/dev/null 2>&1
}

human_size() { # bytes -> human
  numfmt --to=iec --suffix=B --padding=7 "$1" 2>/dev/null || echo "$1"
}

# Relaunch as root if needed — pkexec-friendly
if [[ $EUID -ne 0 ]]; then
  SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]:-$0}")"
  if command -v pkexec >/dev/null 2>&1; then
    exec pkexec env \
      DISPLAY="$DISPLAY" \
      XAUTHORITY="${XAUTHORITY:-$HOME/.Xauthority}" \
      WAYLAND_DISPLAY="$WAYLAND_DISPLAY" \
      XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
      PATH="$PATH" LANG="$LANG" LC_ALL="${LC_ALL:-$LANG}" HOME="$HOME" \
      bash "$SCRIPT_PATH" "$@"
  else
    exec sudo -E bash "$SCRIPT_PATH" "$@"
  fi
fi

# Check deps
MISSING=()
for t in yad pv lsblk dd numfmt stat awk sed grep; do
  need_tool "$t" || MISSING+=("$t")
done
if (( ${#MISSING[@]} > 0 )); then
  yad --error --title="❌ Зависимости отсутствуют" \
      --text="<big><b>Не найдены необходимые программы:</b></big>\n\n<span color='red' size='large'><b>${MISSING[*]}</b></span>\n\n<b>📦 Установите недостающие пакеты:</b>\n\n<b>Debian/Ubuntu:</b>\n<span font='monospace'>sudo apt install yad pv</span>\n\n<b>Fedora:</b>\n<span font='monospace'>sudo dnf install yad pv</span>\n\n<b>Arch Linux:</b>\n<span font='monospace'>sudo pacman -S yad pv</span>" \
      --width=500 --center
  exit 1
fi

TITLE="🖥️ Lintel USB Writer"

# Найти образы в текущей папке
mapfile -t IMAGES < <(printf "%s\n" "$WORKDIR"/lintel_*.disk 2>/dev/null | grep -E 'lintel_.*\.disk$' || true)
if (( ${#IMAGES[@]} == 0 )); then
  yad --error --title="❌ $TITLE" \
      --text="<big><b>Образы Lintel не найдены</b></big>\n\n<span color='red'>В текущем каталоге нет файлов с расширением:</span>\n<span font='monospace' size='large'>lintel_*.disk</span>\n\n<b>💡 Что делать:</b>\n• Поместите файлы образов в папку со скриптом\n• Убедитесь, что имена файлов соответствуют шаблону <span font='monospace'>lintel_*.disk</span>" \
      --width=500 --center
  exit 1
fi

# Сформируем список с метаданными (filename | size | mtime)
IMG_TABLE=()
LATEST_IDX=0
LATEST_TS=0
for idx in "${!IMAGES[@]}"; do
  f="${IMAGES[$idx]}"
  [[ -f "$f" ]] || continue
  sz=$(stat -c '%s' "$f")
  mt=$(stat -c '%y' "$f" | cut -d'.' -f1)
  hs=$(human_size "$sz")
  ts=$(stat -c '%Y' "$f")
  IMG_TABLE+=("FALSE" "$(basename "$f")" "$hs" "$mt")
  if (( ts > LATEST_TS )); then
    LATEST_TS=$ts
    LATEST_IDX=$idx
  fi
done
# пометить последний по дате как выбранный
if (( ${#IMG_TABLE[@]} >= 4 )); then
  IMG_TABLE[$((LATEST_IDX*4))]="TRUE"
fi

# Функция получения списка USB-носителей
get_usb_list() {
  # Получаем корневой диск системы для исключения
  local root_device
  root_device=$(lsblk -no PKNAME "$(df / | tail -1 | awk '{print $1}')" 2>/dev/null | head -1)
  if [[ -z "$root_device" ]]; then
    # Альтернативный способ определения системного диска
    root_device=$(lsblk -no NAME "$(df / | tail -1 | awk '{print $1}')" 2>/dev/null | sed 's/[0-9]*$//' | head -1)
  fi
  
  lsblk -dpno NAME,TRAN,RM,SIZE,MODEL,TYPE \
  | awk -v root_dev="/dev/$root_device" '
    BEGIN { first = 1 }
    $NF=="disk" && $1 !~ /(loop|ram|fd|sr)/ && $1 != root_dev {
      name=$1
      size=$4
      model=""
      for(i=5;i<=NF-1;i++) model = model (model==""?"":" ") $i
      if (model=="") model="Unknown"
      
      # Первое устройство помечаем как выбранное
      selected = first ? "TRUE" : "FALSE"
      first = 0
      printf "%s\n%s\n%s\n%s\n", selected, name, size, model
    }'
}

# ---------- Шаг 1: выбор образа ----------
choose_image() {
  yad --title="🖥️ $TITLE — Выбор образа" \
      --width=800 --height=500 \
      --center \
      --list --radiolist \
      --column="Выбрать:CHK" --column="📁 Файл образа" --column="💾 Размер" --column="📅 Дата создания" \
      --separator="|" \
      --text="<big><b>Выберите образ Lintel для записи на USB-носитель</b></big>\n\n🎯 <i>Автоматически выбран самый новый образ</i>" \
      --button="Дальше!gtk-go-forward:0" --button="Отмена!gtk-cancel:1" \
      "${IMG_TABLE[@]}"
}
# ---------- Шаг 2: выбор устройства ----------
choose_device() {
  local rows_data
  mapfile -t rows_data < <(get_usb_list)
  if (( ${#rows_data[@]} == 0 )); then
    yad --error --title="⚠️ $TITLE" \
        --text="<big><b>USB-носители не обнаружены</b></big>\n\n🔌 Подключите USB-флешку и попробуйте снова\n\n💡 <i>Убедитесь, что устройство правильно подключено</i>" \
        --width=450 --center
    return 2
  fi
  yad --title="🔌 $TITLE — Выбор USB-носителя" \
      --width=850 --height=400 \
      --center \
      --list --radiolist \
      --column="Выбрать:CHK" --column="💾 Устройство" --column="📏 Размер" --column="🏷️ Модель" \
      --separator="|" \
      --text="<big><b>Выберите USB-носитель для записи</b></big>\n\n⚠️ <span color='red'><b>ВНИМАНИЕ:</b></span> <i>Все данные на выбранном устройстве будут удалены!</i>" \
      --button="Назад!gtk-go-back:2" --button="Дальше!gtk-go-forward:0" --button="Отмена!gtk-cancel:1" \
      "${rows_data[@]}"
}
# ---------- Шаг 3: подтверждение ----------
confirm_dialog() {
  local img="$1" dev="$2" size model
  size=$(lsblk -dn -o SIZE "$dev" 2>/dev/null || echo "?")
  model=$(lsblk -dn -o MODEL "$dev" 2>/dev/null || echo "?")
  yad --title="✅ $TITLE — Подтверждение параметров" \
      --center --width=700 --height=400 \
      --form \
      --field="📁 Образ::RO" "$img" \
      --field="💾 Целевое устройство::RO" "$dev" \
      --field="🏷️ Модель::RO" "$model" \
      --field="📏 Размер устройства::RO" "$size" \
      --text="<big><b>Проверьте параметры записи</b></big>\n\n⚠️ <span color='red' size='large'><b>ВНИМАНИЕ!</b></span>\nВсе данные на устройстве <b>$dev</b> будут <span color='red'><b>ПОЛНОСТЬЮ УНИЧТОЖЕНЫ</b></span>\n<span color='blue' size='large'><b>$model</b></span>\n\n🔍 <i>Убедитесь, что выбрано правильное устройство!</i>" \
      --button="Назад!gtk-go-back:2" --button="Записать!gtk-media-record:0" --button="Отмена!gtk-cancel:1"
}

# ---------- Непосредственно запись ----------
do_write() {
  local img="$1" dev="$2"

  # размонтировать все разделы
  lsblk -ln -o NAME,TYPE "$dev" | awk '$2=="part"{print $1}' | while read -r part; do
    sudo umount -f "/dev/$part" 2>/dev/null || true
  done
  sudo udevadm settle || true

  # --- очистка без wipefs ---
  # 1) если есть sgdisk — уберём GPT/MBR метаданные
  if command -v sgdisk >/dev/null 2>&1; then
    sudo sgdisk --zap-all "$dev" || true
  fi

  # 2) занулим первые 16 MiB (MBR/GPT + старые суперблоки)
  sudo dd if=/dev/zero of="$dev" bs=1M count=16 conv=fsync status=none || true

  # 3) занулим последние 16 MiB (backup GPT и хвостовые сигнатуры)
  if command -v blockdev >/dev/null 2>&1; then
    size_mb=$(( $(blockdev --getsize64 "$dev") / 1024 / 1024 ))
    if (( size_mb > 32 )); then
      tail_seek=$(( size_mb - 16 ))
      # seek у dd измеряется в блоках bs -> bs=1M, значит seek в MiB
      sudo dd if=/dev/zero of="$dev" bs=1M seek="$tail_seek" count=16 conv=fsync status=none || true
    fi
  fi
  # --- конец очистки ---

  # запись с красивым прогрессом
  pv -n "$img" | sudo dd of="$dev" bs=4M conv=fsync,noerror status=none \
    2> >(yad --progress --title="🔥 $TITLE — Запись в процессе" \
              --text="<big><b>⚡ Идёт запись образа Lintel...</b></big>\n\n📁 <b>Образ:</b> <span color='blue'>$(basename "$img")</span>\n💾 <b>Устройство:</b> <span color='red'>$dev</span>\n\n<span color='orange'><b>⚠️ НЕ ИЗВЛЕКАЙТЕ USB-НОСИТЕЛЬ!</b></span>\n\n<i>🕐 Процесс может занять несколько минут...</i>" \
              --percentage=0 --auto-close --auto-kill --center --width=600 --height=200)
  sync
}

# ---------- Финальное окно с инструкцией ----------
show_success() {
  local msg="🎉 ГОТОВО! Образ успешно записан! 🎉

✅ Запись завершена успешно

🚀 Как запустить Lintel на Эльбрусе:

🔌 Шаг 1: Вставьте USB-носитель в компьютер Эльбрус и включите питание
⌨️ Шаг 2: Нажмите Пробел для входа в загрузчик
🔍 Шаг 3: Найдите диск с Lintel (команда 'd'), ищите Lintel FS
⚙️ Шаг 4: Настройте загрузку (команда 'c'):
   • Drive: номер диска из команды 'd' (например, 11)
   • Partition: 0
   • Command: Esc
   • Filename: 0 (если что-то есть, сначала сотрите)
   • initrd: Esc
   • autoboot: Esc
🏁 Шаг 5: Запустите систему командой 'p' или 's'

💡 Совет: Настройки можно сохранить командой 'm'"

  yad --info --title="🎉 $TITLE — Успешное завершение" \
      --text="$msg" \
      --width=650 --height=320 \
      --center \
      --button="Отлично!gtk-ok:0"
}

# ---------- Основной сценарий с возможностью «Назад» ----------
STEP=1
SELECTED_IMG=""
SELECTED_DEV=""

while :; do
  case "$STEP" in
    1)
      out=$(choose_image) || rc=$?; rc=${rc:-0}
      if (( rc == 1 )); then exit 1; fi
      IFS='|' read -r chosen filename size mtime <<<"$out"
      if [[ -z "${filename:-}" ]]; then
        yad --warning --title="⚠️ $TITLE" \
            --text="<big><b>Образ не выбран</b></big>\n\n<span color='orange'>Пожалуйста, выберите файл образа для записи</span>\n\n💡 <i>Выберите один из доступных файлов .disk</i>" \
            --width=400 --center
        continue
      fi
      SELECTED_IMG="$WORKDIR/$filename"
      STEP=2
      ;;
    2)
      out=$(choose_device) || rc=$?; rc=${rc:-0}
      if (( rc == 1 )); then exit 1; fi
      if (( rc == 2 )); then STEP=1; continue; fi
      IFS='|' read -r chosen dev size model <<<"$out"
      if [[ -z "${dev:-}" ]]; then
        yad --warning --title="⚠️ $TITLE" \
            --text="<big><b>USB-устройство не выбрано</b></big>\n\n<span color='orange'>Пожалуйста, выберите USB-носитель для записи</span>\n\n💡 <i>Выберите устройство из списка</i>" \
            --width=450 --center
        continue
      fi
      SELECTED_DEV="$dev"
      STEP=3
      ;;
    3)
      confirm_dialog "$SELECTED_IMG" "$SELECTED_DEV" || rc=$?; rc=${rc:-0}
      if (( rc == 1 )); then exit 1; fi
      if (( rc == 2 )); then STEP=2; continue; fi

      # Запись
      if do_write "$SELECTED_IMG" "$SELECTED_DEV"; then
        show_success
        exit 0
      else
        yad --error --title="❌ $TITLE — Ошибка записи" \
            --text="<big><b>Произошла ошибка во время записи!</b></big>\n\n<span color='red'>Не удалось записать образ на устройство</span>\n\n<b>🔧 Возможные причины:</b>\n• Устройство было отключено\n• Недостаточно прав доступа\n• Аппаратная ошибка\n• Недостаточно места\n\n💡 <i>Проверьте подключение и попробуйте снова</i>" \
            --width=500 --center
        exit 2
      fi
      ;;
  esac
done
