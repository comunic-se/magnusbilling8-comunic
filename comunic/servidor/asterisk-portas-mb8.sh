#!/bin/bash
# =============================================================================
# MB8 - deixa o Asterisk na mesma linha do firewall (gerado em 14/12/2026)
#   - RTP 10000-65000 (rtp.conf)
#   - transport TCP na 5060 (pjsip.conf), com o mesmo NAT do UDP
#   - transport TLS na 5061, SÓ se CERT e KEY abaixo existirem
#
# Faz backup de /etc/asterisk e NÃO reinicia o Asterisk.
# A mudança só vale depois de: systemctl restart asterisk  (derruba chamadas:
# fazer de madrugada, antes de 19/12).
#
# Uso (root):  bash asterisk-portas-mb8.sh            -> mostra o que vai mudar
#              bash asterisk-portas-mb8.sh --aplicar  -> aplica
# =============================================================================
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

EXT_IP="201.23.86.146"
LOCAL_NET="172.40.0.0/22"
RTP_INICIO=10000
RTP_FIM=65000
# TLS: caminho do certificado e da chave (PEM). Vazio = não cria o TLS agora.
CERT=""
KEY=""

D=/etc/asterisk
APLICAR=0; [ "${1:-}" = "--aplicar" ] && APLICAR=1
[ "$(id -u)" = 0 ] || { echo "rode como root (sudo -i)"; exit 1; }

echo "== Hoje =="
grep -nE '^\s*rtp(start|end)' "$D/rtp.conf" || echo "rtp.conf: sem rtpstart/rtpend"
grep -nE '^\[transport-' "$D/pjsip.conf" || true

TEM_TCP=0; grep -q '^\[transport-tcp\]' "$D/pjsip.conf" && TEM_TCP=1
TEM_TLS=0; grep -q '^\[transport-tls\]' "$D/pjsip.conf" && TEM_TLS=1
FAZ_TLS=0
if [ $TEM_TLS = 0 ] && [ -n "$CERT" ] && [ -n "$KEY" ]; then
  [ -r "$CERT" ] && [ -r "$KEY" ] && FAZ_TLS=1 || { echo "CERT/KEY não encontrados"; exit 1; }
fi

echo
echo "== Vai mudar =="
echo "- rtp.conf: rtpstart=$RTP_INICIO rtpend=$RTP_FIM"
[ $TEM_TCP = 0 ] && echo "- pjsip.conf: + [transport-tcp] 0.0.0.0:5060" || echo "- transport-tcp já existe (não mexe)"
if [ $TEM_TLS = 1 ]; then echo "- transport-tls já existe (não mexe)"
elif [ $FAZ_TLS = 1 ]; then echo "- pjsip.conf: + [transport-tls] 0.0.0.0:5061"
else echo "- TLS: NÃO criado (preencha CERT e KEY no topo para criar)"; fi

[ $APLICAR = 1 ] || { echo; echo "Nada alterado. Para aplicar: bash $0 --aplicar"; exit 0; }

BK=/root/asterisk-antes-portas-$(date +%Y%m%d-%H%M%S).tgz
tar czf "$BK" -C / etc/asterisk
echo; echo "Backup: $BK"

# rtp.conf
if grep -qE '^\s*rtpstart' "$D/rtp.conf"; then
  sed -i -E "s/^\s*rtpstart\s*=.*/rtpstart=$RTP_INICIO/" "$D/rtp.conf"
else
  sed -i "/^\[general\]/a rtpstart=$RTP_INICIO" "$D/rtp.conf"
fi
if grep -qE '^\s*rtpend' "$D/rtp.conf"; then
  sed -i -E "s/^\s*rtpend\s*=.*/rtpend=$RTP_FIM/" "$D/rtp.conf"
else
  sed -i "/^rtpstart=/a rtpend=$RTP_FIM" "$D/rtp.conf"
fi

nat_linhas() {
  echo "external_media_address = $EXT_IP"
  echo "external_signaling_address = $EXT_IP"
  echo "local_net = $LOCAL_NET"
}

if [ $TEM_TCP = 0 ]; then
  { echo; echo "; Comunic 14/12/2026 - TCP na 5060"
    echo "[transport-tcp]"; echo "type = transport"; echo "protocol = tcp"
    echo "bind = 0.0.0.0:5060"; nat_linhas; } >> "$D/pjsip.conf"
fi
if [ $FAZ_TLS = 1 ]; then
  { echo; echo "; Comunic 14/12/2026 - TLS na 5061"
    echo "[transport-tls]"; echo "type = transport"; echo "protocol = tls"
    echo "bind = 0.0.0.0:5061"; echo "cert_file = $CERT"; echo "priv_key_file = $KEY"
    echo "method = tlsv1_2"; nat_linhas; } >> "$D/pjsip.conf"
fi

echo
echo "== Depois =="
grep -nE '^\s*rtp(start|end)' "$D/rtp.conf"
grep -nE '^\[transport-' "$D/pjsip.conf"
cat <<FIM

Aplicado nos arquivos. Ainda NÃO vale: reinicie de madrugada:
    systemctl restart asterisk
Depois confira:
    asterisk -rx "pjsip show transports"
    asterisk -rx "rtp show settings"
    ss -lntup | grep -E ':5060|:5061'
Para voltar:  tar xzf $BK -C / && systemctl restart asterisk
FIM
