#!/bin/bash
# instalar.sh - Flop-Pi: kiosco de máquina virtual para Raspberry Pi / Flop-Pi: virtual machine kiosk for Raspberry Pi
# Instalador bilingüe con menús y barras de progreso (whiptail) / Bilingual installer with menus and progress bars (whiptail)
set -e

# --- Idioma / Language ---
if [ -z "$IDIOMA" ]; then
  case "${LANG:-}" in
    es*) IDIOMA=es ;;
    *)   IDIOMA=en ;;
  esac
fi

# t "texto en español" "text in English" / t "Spanish text" "English text"
t() { if [ "$IDIOMA" = es ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }

[ "$(id -u)" -eq 0 ] || { echo "$(t "Ejecuta: sudo ./instalar.sh" "Run: sudo ./instalar.sh")"; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "$(t "Necesitas Raspberry Pi OS de 64 bits" "You need 64-bit Raspberry Pi OS")"; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
USUARIO="${SUDO_USER:-$(logname 2>/dev/null || echo pi)}"
DATA=/var/lib/flop-pi
CMD=/boot/firmware/cmdline.txt
CONF=/etc/flop-pi.conf
TAM_IMAGEN_GB=16   # tamaño de la imagen preparada / size of the prepared image
RESERVA_GB=1       # espacio libre que se deja al sistema / free space left for the system
NL=$'\n'           # salto de línea para los diálogos / newline for dialogs

espacio_libre_gb() { df -BG --output=avail "$1" | tail -n1 | tr -dc '0-9'; }

# Diálogos / Dialogs (whiptail)
BT="Flop-Pi"
if [ "$IDIOMA" = es ]; then
  SI="Sí"; NO="No"; OK="Aceptar"; CANCELAR="Cancelar"
else
  SI="Yes"; NO="No"; OK="OK"; CANCELAR="Cancel"
fi

# dlg: whiptail con los botones traducidos; el valor elegido sale por stdout / whiptail with translated buttons; the chosen value goes to stdout
dlg() {
  whiptail --backtitle "$BT" --ok-button "$OK" --cancel-button "$CANCELAR" \
    --yes-button "$SI" --no-button "$NO" "$@" 3>&1 1>&2 2>&3
}

# Salida limpia si el usuario cancela / Clean exit if the user cancels
cancelar() { echo "$(t "Instalación cancelada." "Installation cancelled.")"; exit 1; }

# barra: transición corta entre pantallas (visual) / barra: short transition between screens (visual only)
barra() {
  local i
  ( for i in 0 20 40 60 80 100; do printf 'XXX\n%s\n%s\nXXX\n' "$i" "$1"; sleep 0.4; done ) \
    | dlg --title "$BT" --gauge "$1" 8 70 0
}

# descomprimir: barra con el avance real, según el tamaño del fichero que se escribe / decompress: bar with real progress, based on the size of the file being written
descomprimir() {   # descomprimir ORIGEN DESTINO / decompress SOURCE DEST
  local origen="$1" destino="$2" total pct tam xz_pid
  total=$((TAM_IMAGEN_GB * 1024 * 1024 * 1024))
  xz -dc "$origen" > "$destino" &
  xz_pid=$!
  (
    while kill -0 "$xz_pid" 2>/dev/null; do
      tam=$(stat -c %s "$destino" 2>/dev/null || echo 0)
      pct=$((tam * 100 / total))
      [ "$pct" -gt 99 ] && pct=99
      printf 'XXX\n%s\n%s\nXXX\n' "$pct" "$(t "Descomprimiendo la imagen..." "Decompressing the image...")"
      sleep 2
    done
    printf 'XXX\n100\n%s\nXXX\n' "$(t "Imagen lista" "Image ready")"
  ) | dlg --title "$BT" --gauge "$(t "Preparando la imagen preconfigurada" "Preparing the preconfigured image")" 8 70 0
  wait "$xz_pid" || { echo "$(t "Error al descomprimir la imagen." "Error decompressing the image.")"; exit 1; }
}

# 1. Paquetes / Packages (whiptail incluido para los menús / whiptail included for the menus)
echo "$(t "Instalando paquetes..." "Installing packages...")"
apt-get update
apt-get install -y qemu-system-x86 qemu-system-gui qemu-utils socat xinit openbox \
  x11-xserver-utils unclutter mpv pulseaudio-utils xz-utils whiptail

dlg --title "$BT" --msgbox \
  "$(t "Bienvenido. Vamos a preparar el disco de la máquina virtual." "Welcome. We are going to prepare the virtual machine disk.")" 8 66 || true

# 2. Disco: conservar el existente, imagen preparada o disco vacío / Disk: keep existing, prepared image or empty disk
mkdir -p "$DATA"

EXISTENTE=""
for f in "$DATA"/*.img "$DATA"/*.qcow2; do   # busca discos ya creados / look for disks already created
  if [ -f "$f" ]; then EXISTENTE="$f"; break; fi
done

IMG_FINAL="$EXISTENTE"
if [ -n "$EXISTENTE" ]; then
  if dlg --title "$(t "Disco existente" "Existing disk")" --yesno \
      "$(t "Ya existe un disco en:${NL}${EXISTENTE}${NL}${NL}¿Conservarlo?" "A disk already exists at:${NL}${EXISTENTE}${NL}${NL}Keep it?")" 11 72; then
    :   # conservar / keep
  elif dlg --title "$(t "Confirmar" "Confirm")" --defaultno --yesno \
      "$(t "Se borrará ${EXISTENTE} con todo lo que tiene dentro.${NL}${NL}¿Continuar?" "${EXISTENTE} and everything on it will be deleted.${NL}${NL}Continue?")" 10 72; then
    rm -f "$EXISTENTE"   # el usuario confirma el borrado / the user confirmed the deletion
    IMG_FINAL=""
  fi
fi

if [ -z "$IMG_FINAL" ]; then
  LIBRE=$(espacio_libre_gb "$DATA")
  OPCION=$(dlg --title "$(t "Tipo de disco" "Disk type")" --default-item 1 --menu \
    "$(t "Espacio libre en la tarjeta: ${LIBRE} GB" "Free space on the card: ${LIBRE} GB")" 13 72 2 \
    1 "$(t "Imagen preparada, con el sistema ya instalado (${TAM_IMAGEN_GB} GB)" "Prepared image, system already installed (${TAM_IMAGEN_GB} GB)")" \
    2 "$(t "Disco vacío: tú eliges el tamaño e instalas el sistema" "Empty disk: you choose the size and install the system")") || cancelar

  if [ "$OPCION" = 2 ]; then
    MAX_GB=$((LIBRE - RESERVA_GB))   # máximo que cabe con la reserva / maximum that fits with the reserve
    if [ "$MAX_GB" -lt 1 ]; then
      dlg --title "$BT" --msgbox "$(t "No hay espacio suficiente para un disco vacío." "Not enough space for an empty disk.")" 8 64 || true
      exit 1
    fi

    while true; do
      TAM=$(dlg --title "$(t "Tamaño del disco" "Disk size")" --inputbox \
        "$(t "Tamaño en GB (máximo ${MAX_GB}):" "Size in GB (maximum ${MAX_GB}):")" 9 64 "$MAX_GB") || cancelar
      if [[ "$TAM" =~ ^[0-9]+$ ]] && [ "$TAM" -ge 1 ] && [ "$TAM" -le "$MAX_GB" ]; then
        break
      fi
      dlg --title "$BT" --msgbox \
        "$(t "Tamaño no válido. Debe estar entre 1 y ${MAX_GB} GB." "Invalid size. It must be between 1 and ${MAX_GB} GB.")" 8 64 || true
    done

    FORMATO=$(dlg --title "$(t "Formato del disco" "Disk format")" --default-item 1 --menu \
      "$(t "Elige el formato del disco" "Choose the disk format")" 13 72 2 \
      1 "$(t "raw: el más simple y rápido. Recomendado" "raw: simplest and fastest. Recommended")" \
      2 "$(t "qcow2: permite instantáneas para volver atrás; algo más lento" "qcow2: allows snapshots to go back; a bit slower")") || cancelar

    barra "$(t "Creando el disco..." "Creating the disk...")"
    if [ "$FORMATO" = 2 ]; then
      IMG_FINAL="$DATA/disco.qcow2"
      qemu-img create -f qcow2 "$IMG_FINAL" "${TAM}G"   # disperso: ocupa casi nada al principio / sparse: uses almost no space at first
    else
      IMG_FINAL="$DATA/disco.img"
      truncate -s "${TAM}G" "$IMG_FINAL"   # disperso: ocupa casi nada al principio / sparse: uses almost no space at first
    fi
  else
    NECESARIO=$((TAM_IMAGEN_GB + RESERVA_GB))
    if [ "$LIBRE" -lt "$NECESARIO" ]; then
      dlg --title "$BT" --msgbox \
        "$(t "Espacio insuficiente: hacen falta ${NECESARIO} GB libres y hay ${LIBRE} GB." "Not enough space: you need ${NECESARIO} GB free and there are ${LIBRE} GB.")" 8 70 || true
      exit 1
    fi
    barra "$(t "Comprobando la imagen..." "Checking the image...")"
    if ! (cd "$HERE/image" && sha256sum -c --status SHA256SUMS); then   # comprueba la integridad / checks integrity
      dlg --title "$BT" --msgbox \
        "$(t "La imagen está dañada o incompleta. Vuelve a descargar el repositorio." "The image is damaged or incomplete. Download the repository again.")" 8 70 || true
      exit 1
    fi
    IMG_FINAL="$DATA/freedos14full.img"
    descomprimir "$HERE/image/freedos14full.img.xz" "$IMG_FINAL"
  fi
fi

if [ -f "$HERE/media/intro.mp4" ]; then   # vídeo de introducción opcional / optional intro video
  cp "$HERE/media/intro.mp4" "$DATA/intro.mp4"
fi

# El script lee la ruta del disco desde este fichero / The script reads the disk path from this file
echo "IMG=\"$IMG_FINAL\"" > "$CONF"
chmod 644 "$CONF"

# 3. Configuración con barra de progreso / Configuration with progress bar
# La barra avanza en cada paso: cuenta los pasos y llama a paso "texto" / The bar advances at each step: count the steps and call paso "text"
TOTAL_PASOS=12
PASO=0
exec 9> >(dlg --title "$BT" --gauge "$(t "Configurando el sistema..." "Configuring the system...")" 8 70 0)
paso() {
  PASO=$((PASO + 1))
  printf 'XXX\n%s\n%s\nXXX\n' "$((PASO * 100 / TOTAL_PASOS))" "$1" >&9
}

paso "$(t "Copiando scripts y servicio..." "Copying scripts and service...")"
install -m 755 "$HERE/src/flop-pi.sh" /usr/local/bin/flop-pi.sh
install -m 755 "$HERE/src/flop-pi-xinitrc" /usr/local/bin/flop-pi-xinitrc
install -m 644 "$HERE/src/90-floppy-usb.rules" /etc/udev/rules.d/90-floppy-usb.rules
install -m 644 "$HERE/src/flop-pi.service" /etc/systemd/system/flop-pi.service
sed -i "s/^RUN_USER=.*/RUN_USER=$USUARIO/" /usr/local/bin/flop-pi.sh   # usuario que ejecuta el instalador / user running the installer
udevadm control --reload
udevadm trigger --subsystem-match=block

paso "$(t "Configurando Openbox..." "Configuring Openbox...")"
mkdir -p /root/.config/openbox   # el servicio corre como root / the service runs as root
if [ -f /root/.config/openbox/rc.xml ] && [ ! -f /root/.config/openbox/rc.xml.bak ]; then
  cp /root/.config/openbox/rc.xml /root/.config/openbox/rc.xml.bak
fi
install -m 644 "$HERE/src/openbox-rc.xml" /root/.config/openbox/rc.xml

paso "$(t "Activando sesión de usuario al arrancar..." "Enabling user session at boot...")"
loginctl enable-linger "$USUARIO"   # PipeWire disponible sin login / PipeWire available without login

paso "$(t "Ocultando mensajes de arranque..." "Hiding boot messages...")"
[ -f "$CMD.bak" ] || cp "$CMD" "$CMD.bak"   # copia de seguridad, solo la primera vez / backup, first time only
for opt in quiet loglevel=0 logo.nologo vt.global_cursor_default=0 consoleblank=0 systemd.show_status=0 fbcon=map:9; do
  grep -q -w -- "$opt" "$CMD" || sed -i "s/\$/ $opt/" "$CMD"
done
grep -q -w "console=tty3" "$CMD" || sed -i "s/console=tty1/console=tty3/" "$CMD"

paso "$(t "Desactivando login en tty1..." "Disabling login on tty1...")"
systemctl mask getty@tty1.service

paso "$(t "Activando el servicio..." "Enabling the service...")"
systemctl daemon-reload
systemctl enable flop-pi.service

paso "$(t "Arranque en consola, sin escritorio..." "Console boot, no desktop...")"
systemctl set-default multi-user.target
systemctl disable lightdm 2>/dev/null || true

paso "$(t "Quitando el asistente de bienvenida..." "Removing the welcome wizard...")"
rm -f /etc/xdg/autostart/piwiz.desktop
grep -q "^disable_splash=1" /boot/firmware/config.txt || printf "\n[all]\ndisable_splash=1\n" >> /boot/firmware/config.txt

paso "$(t "Acelerando el arranque..." "Speeding up boot...")"
systemctl disable cloud-init-local.service cloud-init-main.service cloud-init-network.service cloud-config.service cloud-final.service 2>/dev/null || true
systemctl disable NetworkManager-wait-online.service 2>/dev/null || true

paso "$(t "Tema de arranque sin imagen..." "Boot theme without image...")"
plymouth-set-default-theme -R text 2>/dev/null || true

paso "$(t "Terminando..." "Finishing...")"
exec 9>&-
sleep 1

# 4. Fin: ofrecer reinicio / End: offer reboot
if dlg --title "$BT" --yesno \
    "$(t "Instalación completada.${NL}${NL}¿Reiniciar ahora para aplicar los cambios?" "Installation complete.${NL}${NL}Reboot now to apply the changes?")" 9 66; then
  echo "$(t "Reiniciando..." "Rebooting...")"
  reboot
else
  echo "$(t "Instalación completada. Puedes reiniciar más tarde con: sudo reboot" "Installation complete. You can reboot later with: sudo reboot")"
fi
