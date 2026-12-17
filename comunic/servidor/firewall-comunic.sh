#!/bin/bash
# =============================================================================
# Firewall do MB8 (Comunic) - gerado em 14/12/2026
#
#   80/443 TCP ............ qualquer origem (painel)
#   22 TCP ................ só ADMIN_IPS + SSH_EXTRA
#   5060 UDP/TCP .......... só os IPs liberados (lista no fim do arquivo)
#   5061 TCP (TLS) ........ só os IPs liberados
#   10000-65000 UDP (RTP) . ver RTP_ORIGEM
#   ICMP .................. tipos 3/11/12 liberados; ping só de ADMIN + liberados
#   resto ................. DROP (com log limitado, prefixo "COMUNIC-DROP")
#
# Não mexe no fail2ban nem em outras regras: tudo fica na chain COMUNIC-IN,
# chamada logo depois das chains do fail2ban.
#
# Uso (como root):
#   bash firewall-comunic.sh testar       aplica e DESFAZ sozinho em 5 min
#   bash firewall-comunic.sh confirmar    cancela o desfazer (depois de testar)
#   bash firewall-comunic.sh instalar     copia p/ /usr/local/sbin + ativa no boot
#   bash firewall-comunic.sh aplicar      aplica sem desfazer (usado no boot)
#   bash firewall-comunic.sh remover      tira tudo (volta como estava)
#   bash firewall-comunic.sh status
# =============================================================================
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# ---- PREENCHER ---------------------------------------------------------------
ADMIN_IPS=( )                 # IP(s) fixo(s) da Comunic p/ SSH. Ex.: ( "201.93.4.10" )
SSH_EXTRA=( "20.206.68.33" )  # MB7 -> MB8 (sincronização até 20/12). Tirar depois.
RTP_ORIGEM="any"              # "any" = RTP de qualquer origem (recomendado)
                              # "lista" = RTP só dos IPs liberados
# -----------------------------------------------------------------------------

CHAIN=COMUNIC-IN
SET_SIP=comunic_sip
SET_ADM=comunic_admin
REVERT_PID=/run/firewall-comunic-desfazer.pid
DESTINO=/usr/local/sbin/firewall-comunic.sh
UNIT=/etc/systemd/system/firewall-comunic.service

erro() { echo "ERRO: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || erro "rode como root (sudo -i)"

lista_ips() {  # IPs liberados: linhas depois de __IPS__, sem comentários
  sed -n '/^__IPS__$/,$p' "$0" | tail -n +2 | sed 's/#.*//' | awk 'NF{print $1}'
}

carregar_set() {  # $1 = nome do set; stdin = IPs
  local tmp="$1-novo"
  ipset create -exist "$1" hash:net family inet
  ipset create -exist "$tmp" hash:net family inet
  ipset flush "$tmp"
  while read -r ip; do ipset add -exist "$tmp" "$ip"; done
  ipset swap "$tmp" "$1"
  ipset destroy "$tmp"
}

tirar_jump() {
  while iptables -C INPUT -j "$CHAIN" 2>/dev/null; do iptables -D INPUT -j "$CHAIN"; done
}

remover() {
  tirar_jump
  iptables -F "$CHAIN" 2>/dev/null || true
  iptables -X "$CHAIN" 2>/dev/null || true
  ipset destroy "$SET_SIP" 2>/dev/null || true
  ipset destroy "$SET_ADM" 2>/dev/null || true
  echo "Firewall Comunic removido (regras de antes continuam valendo)."
}

aplicar() {
  [ ${#ADMIN_IPS[@]} -gt 0 ] || erro "preencha ADMIN_IPS no topo do script (senão você perde o SSH)"
  command -v ipset >/dev/null || { apt-get update -qq && apt-get install -y -qq ipset; }

  lista_ips | carregar_set "$SET_SIP"
  printf '%s\n' "${ADMIN_IPS[@]}" "${SSH_EXTRA[@]}" | carregar_set "$SET_ADM"
  echo "IPs liberados (SIP): $(ipset list "$SET_SIP" | grep -c '^[0-9]')   admin/SSH: $(ipset list "$SET_ADM" | grep -c '^[0-9]')"

  iptables -N "$CHAIN" 2>/dev/null || iptables -F "$CHAIN"
  local A=(iptables -A "$CHAIN")
  "${A[@]}" -i lo -j ACCEPT
  "${A[@]}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  "${A[@]}" -m conntrack --ctstate INVALID -j DROP
  # ICMP: erros (destino inalcançável/PMTU, tempo excedido, parâmetro) sempre
  for t in 3 11 12; do "${A[@]}" -p icmp --icmp-type "$t" -j ACCEPT; done
  "${A[@]}" -p icmp --icmp-type echo-request -m set --match-set "$SET_ADM" src -j ACCEPT
  "${A[@]}" -p icmp --icmp-type echo-request -m set --match-set "$SET_SIP" src -j ACCEPT
  "${A[@]}" -p icmp -j DROP
  # SSH
  "${A[@]}" -p tcp --dport 22 -m set --match-set "$SET_ADM" src -j ACCEPT
  # Painel
  "${A[@]}" -p tcp -m multiport --dports 80,443 -j ACCEPT
  # SIP
  "${A[@]}" -p udp --dport 5060 -m set --match-set "$SET_SIP" src -j ACCEPT
  "${A[@]}" -p tcp -m multiport --dports 5060,5061 -m set --match-set "$SET_SIP" src -j ACCEPT
  # RTP
  if [ "$RTP_ORIGEM" = "lista" ]; then
    "${A[@]}" -p udp --dport 10000:65000 -m set --match-set "$SET_SIP" src -j ACCEPT
  else
    "${A[@]}" -p udp --dport 10000:65000 -j ACCEPT
  fi
  # Resto: log limitado + DROP
  "${A[@]}" -m limit --limit 6/min -j LOG --log-prefix "COMUNIC-DROP " --log-level 4
  "${A[@]}" -j DROP

  # Jump logo depois das chains do fail2ban (f2b-*), antes de qualquer outra regra
  tirar_jump
  local pos
  pos=$(( $(iptables -S INPUT | grep -c -- '-j f2b-' || true) + 1 ))
  iptables -I INPUT "$pos" -j "$CHAIN"
  echo "Firewall Comunic aplicado (INPUT posição $pos)."
}

case "${1:-}" in
  testar)
    aplicar
    nohup bash -c "sleep 300; bash '$(readlink -f "$0")' remover" >/var/log/firewall-comunic-desfazer.log 2>&1 &
    echo $! > "$REVERT_PID"
    echo
    echo ">>> Em 5 minutos tudo será DESFEITO sozinho."
    echo ">>> Abra uma SEGUNDA sessão SSH agora. Se entrar e as ligações estiverem ok:"
    echo ">>>     bash $0 confirmar"
    ;;
  confirmar)
    if [ -f "$REVERT_PID" ] && kill "$(cat "$REVERT_PID")" 2>/dev/null; then
      rm -f "$REVERT_PID"; echo "Desfazer automático cancelado. Rode 'instalar' para valer no boot."
    else
      echo "Nenhum desfazer pendente."
    fi
    ;;
  instalar)
    install -m 700 "$0" "$DESTINO"
    cat > "$UNIT" <<UNIT
[Unit]
Description=Firewall Comunic (MB8)
After=network-online.target fail2ban.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$DESTINO aplicar
ExecStop=$DESTINO remover
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable firewall-comunic.service
    echo "Instalado em $DESTINO e ativado no boot (firewall-comunic.service)."
    echo "Para mudar IPs depois: edite $DESTINO e rode: systemctl restart firewall-comunic"
    ;;
  aplicar) aplicar ;;
  remover) remover ;;
  status)
    iptables -S INPUT | grep -n -- "-j $CHAIN" || echo "jump COMUNIC-IN: ausente"
    iptables -L "$CHAIN" -n -v --line-numbers 2>/dev/null || echo "chain $CHAIN: ausente"
    ipset list -t "$SET_SIP" 2>/dev/null | grep -E 'Name|entries' || true
    ;;
  *) sed -n '2,25p' "$0"; exit 1 ;;
esac
exit 0

# ---- IPs LIBERADOS p/ SIP (5060 UDP/TCP, 5061 TCP) --------------------------
# Um IP ou rede por linha; '#' é comentário. Fonte: NSG do MB7 (Azure) limpa
# + configuração do MB8 + e-mails da TIP e da Datora (14/12/2026).
# Fora da lista de propósito: IPs privados do Azure (10.x), 201.23.86.146
# (o próprio MB8), regras só da Yeastar (Magnus-Yeastar, FluxTecnologia),
# 187.60.0.0/24 (Datora errada; corrigida p/ 187.60.60.0/24).
# VMs da Magalu sem SIP ficaram fora: unifi, vaultwarden, comunic-agenda,
# deskcomm-homolog (desligada) e o proprio mb8.
__IPS__
# Rede interna da Magalu (mesma /22 do MB8: VMs que falem pelo IP interno)
172.40.0.0/22
# VMs Comunic na Magalu que faltavam (inventario 14/12/2026)
177.93.130.128   # comunic-sip
201.23.65.146    # zp-telefonia
201.23.16.17     # saftech
201.23.79.35     # saftechv7
# TIP oficial (e-mail 14/12/2026)
168.197.138.162
168.197.138.163
186.209.45.19
186.209.52.214
216.10.29.131
216.10.29.132
# Datora (e-mail NOC 14/12/2026)
187.60.60.0/24
# Comunic-Yeastar
4.228.56.50
54.232.93.145
201.93.4.10
187.34.230.174
# OpenAI
13.79.45.80/28
23.98.140.64/28
40.67.149.176/28
40.83.204.240/28
# Yeastar-SBC
187.34.229.32
179.94.74.17
201.53.224.114
# TMP_Apagar
187.75.57.163   # TEMPORARIO - conferir
# VM-RecepcionistaIA
201.23.85.11
# Pedretti-Yeastar
201.54.19.90
# Fortiline-Yeastar
169.150.1.176
# Viacao-SCS
201.54.20.109
# Atom-IP
177.197.64.159
# Viazap
177.107.239.3
# VendaDaCruz
191.252.184.35
201.54.3.193
# Yeastar-Alamo
201.23.81.132
# Yeastar-Isbet
201.23.85.104
# BRDID
189.113.38.59
186.209.45.20
186.227.151.131
# SBC-Algar-SP
201.48.56.86
# SBC-Algar-FAC
187.32.41.246
# SBC-Algar-Ula
201.48.149.14
# Directcall
189.84.133.135
189.84.133.111
189.84.129.12
189.84.129.112
# Voxbeam
108.59.2.133
108.59.2.142
95.211.119.240
52.0.171.181
108.59.2.134   # visto no MB8, nao estava na planilha
# Voxbeam-Audio-RTP
80.84.30.41
# IPs-Nvoip
54.233.253.44
52.67.248.54
18.231.18.98
54.94.18.82
18.228.65.27
# TIP-TVN (lista antiga, mantidos por decisao 14/12)
168.197.138.16   # provavel .162/.163
38.255.81.82
186.206.52.213   # provavel 186.209.52.213
189.113.47.239
186.206.45.19   # provavel 186.209.45.19
18.229.62.249
177.38.217.132
191.252.200.36
186.202.57.122
131.196.42.107
191.252.110.31
# TIP-TVN (lista antiga, configurados no MB8)
187.103.161.130
187.103.161.238
200.80.119.43
186.209.52.215
177.20.160.62
132.255.46.7
201.76.129.238
131.196.42.98
201.76.129.254
186.251.148.49
132.255.46.11
201.87.150.35
201.87.150.37
132.255.46.2
177.105.192.208
189.50.180.76
187.109.107.157
206.206.74.100
186.227.149.195
177.47.80.26
191.5.164.20
186.232.248.19
186.224.101.227
177.11.176.6
143.0.204.34
45.163.145.98
179.96.253.114
131.196.42.103
190.89.34.254
186.224.30.210
132.255.46.18
201.157.206.21
187.45.120.2
187.109.107.156
186.251.148.30
200.97.114.118
200.97.69.118
177.52.175.203
177.52.175.206
186.248.193.11
201.48.56.28
201.48.10.3
179.108.112.6
179.108.112.38
179.108.112.46
177.53.17.40
177.39.216.160
177.38.216.61
177.38.217.26
187.103.161.43
177.11.49.223
186.233.208.122
45.225.6.11
186.209.52.211
138.204.127.35
131.0.112.29
186.209.52.213
54.232.88.105
189.113.47.138
45.185.28.35
177.124.64.171
131.161.204.20
132.255.179.187
187.121.160.43
187.121.160.42
138.97.39.170
177.36.222.126
177.155.104.93
170.79.87.197
177.154.192.54
177.53.236.114
177.155.96.7
167.250.232.7
177.20.209.117
177.155.104.30
181.191.19.194
138.97.36.98
177.124.64.173
187.121.160.126
187.63.151.94
187.109.107.154
179.108.84.130
179.109.32.34
177.137.116.99
186.227.148.69
177.36.222.158
168.0.112.58
170.79.73.22
191.5.217.6
191.5.217.118
191.242.48.149
189.50.180.75
45.227.156.30
177.125.242.230
187.108.16.17
187.108.17.23
187.108.17.21
187.109.17.135
177.36.222.162
177.152.0.186
45.186.251.70
177.36.220.10
170.150.237.138
177.74.144.20
132.255.46.29
132.255.46.19
132.255.46.15
191.5.217.178
131.0.88.12
138.122.104.57
186.206.45.20   # provavel 186.209.45.20
186.227.151.132
# GTGI
199.59.96.173
45.166.192.15
200.201.197.137
200.201.197.135
# Proelis
201.54.22.24
# Jobin-Instant
137.131.180.13
# 3CX-Comunic
20.206.129.221
# 3CX-ComunicSE
191.252.178.133
# Kgepel
201.23.82.77
# 3CX-Ambicamp
201.23.81.126
# 3CX-DonnaCarioca
201.54.3.65
201.23.84.114
# 3CX-LFNETO
201.23.82.232
# 3CX-ViacaoSCS-AGRTelecom
201.23.82.11
# Yeastar-SolucaoSistemas
201.23.85.21
# 3CX-Coprevi
179.190.4.195
# Yeastar-Farmelhor
201.23.85.30
# 3CX-ARSP
201.23.82.230
# 3CX-BragaContabilidade
201.54.18.143
# 3CX-RonaldoGaieski
3.128.253.136
# TurboNet
45.227.52.0/22
# ObjetivoTelematica
18.230.200.158
# 3CX-FanTR
201.23.83.0   # IP publico real da VM fantr (inventario Magalu)
# AGR-Telecom-HOB
177.155.75.41
177.137.253.48
# TurboNet-Provisorio
45.224.164.0/24   # TEMPORARIO - conferir
# Jobin
201.54.0.203
# Jobin-BTG
177.66.196.109
# 2M-Contabilidade
201.54.16.10
201.54.13.11
# 3CX-FormulaExata
201.23.83.5
# 3CX-Transcouto
201.54.3.254
# Yeastar-JJLima
201.23.84.137
# Venancio-Yeastar
201.23.14.181
# Yeastar-LojasAldo
201.23.85.23
# Forthe-Yeastar
201.54.0.46
# Parazao-Yeastar
201.23.67.103
# 3CX-AGRTelecom
144.126.149.149
186.249.135.229
# 3CX-TrialComunic
216.238.119.153   # TEMPORARIO - conferir
# 3CX-Geraes
201.54.18.142
# Caplast
201.23.82.196
# 3CX-Contar
201.23.64.225
172.40.3.180
# 3CX-Rareway
201.23.2.92
# Yeastar-SerraVerde
201.23.84.150
# Yeastar-BWT
201.23.84.163
# Integralizar
201.23.85.74
# 3CX-MagicTour
201.54.16.6
# 3CX-Isbet
201.54.18.153
# Prefeitura-Encantado
201.23.85.6
# PoloTelecom
177.53.141.60
191.31.100.199
177.11.49.75
# Linche-Yeastar
201.23.84.224
201.23.83.170
# Dimebras-Yeastar
201.54.18.151
# ColdLine-Yeastar
201.23.77.227
# MB7 (transicao ate desligar)
20.206.68.33
