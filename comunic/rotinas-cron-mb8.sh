#!/bin/bash
# Comunic - rotinas de cron do MagnusBilling 8 (oficial magnussolution/magnusbilling)
#
# Lista, mostra o impacto, habilita e testa as rotinas que o MagnusBilling oficial
# instala no cron (script/install.sh + migracoes do UpdateMysql), sem mexer nas
# linhas da Comunic (RecurringCredit, vigia, conferencia semanal).
#
# Uso (como root: sudo -i antes):
#   bash rotinas-cron-mb8.sh                     # = --listar
#   bash rotinas-cron-mb8.sh --validar           # confere TUDO (servicos, chamada, banco, comandos, Comunic, cron)
#   bash rotinas-cron-mb8.sh --listar            # situacao de cada rotina no cron
#   bash rotinas-cron-mb8.sh --testar-email --confirmo  # manda 1 e-mail de teste
#   bash rotinas-cron-mb8.sh --previa            # o que cada rotina faria HOJE (so leitura)
#   bash rotinas-cron-mb8.sh --testar NOME...    # roda a rotina 1 vez agora e mostra o resultado
#   bash rotinas-cron-mb8.sh --testar seguras    # testa todas as do grupo "segura"
#   bash rotinas-cron-mb8.sh --habilitar NOME... # liga no cron (backup antes)
#   bash rotinas-cron-mb8.sh --habilitar seguras
#   Rotinas que mandam e-mail/ligacao/WhatsApp ou que cobram saldo exigem --confirmo.
#   update.sh (atualizacao automatica oficial) NUNCA e ligada: a Comunic atualiza
#   pelo comunic/atualizar-mb8.sh.
#
# Logs dos testes: /root/teste-rotinas-AAAAMMDD-HHMMSS/<rotina>.log

set -o pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
MB=/var/www/html/mbilling
DB=mbilling
AGORA=$(date +%Y%m%d-%H%M%S)

# nome|arquivo (root=crontab do root, etc=/etc/crontab)|grupo|tempo max teste (s)|linha oficial|o que faz
ROTINAS=$(cat <<'EOF'
SummaryTablesCdr|root|segura|600|*/2 * * * * flock -n /tmp/SummaryTablesCdr.lock php /var/www/html/mbilling/cron.php SummaryTablesCdr|resumos de CDR do painel (dashboard, relatorios por dia/mes)
statussystem|root|segura|120|* * * * * php /var/www/html/mbilling/cron.php statussystem|grafico de status do sistema (CPU, memoria, chamadas)
callchart|root|segura|30|* * * * * php /var/www/html/mbilling/cron.php callchart|chamadas online / grafico de chamadas (fica em laco ate o minuto 59)
TrunkSIPCodes|root|segura|120|* * * * * php /var/www/html/mbilling/cron.php TrunkSIPCodes|codigos SIP dos troncos (log /var/log/asterisk/magnus)
didwww|root|segura|60|* * * * * php /var/www/html/mbilling/cron.php didwww|ativa DIDs comprados na DIDWW (so age se houver chave DIDWW)
Backup|root|segura|900|0 2 * * * php /var/www/html/mbilling/cron.php Backup|backup diario do banco + /etc/asterisk em /usr/local/src/magnus/backup
clear_memory|root|segura|30|0 4 * * * /var/www/html/mbilling/protected/commands/clear_memory|limpa cache de memoria se uso > 50% e mata processos falsos "mbilling*"
SipTrace|etc|segura|90|*/2 * * * * root flock -n /tmp/siptrace.lock php /var/www/html/mbilling/cron.php SipTrace|captura SIP (ngrep) pedida no menu SIP Trace
cryptocurrency|etc|segura|60|* * * * * root php /var/www/html/mbilling/cron.php cryptocurrency|confere pagamentos em criptomoeda (so age se o metodo existir)
failtwobanip|etc|envia|120|*/2 * * * * root flock -n /tmp/failtwobanip.lock php /var/www/html/mbilling/cron.php failtwobanip|sincroniza o menu Firewall com o fail2ban e REESCREVE o ignoreip do jail.local
alarm|root|envia|120|*/5 * * * * php /var/www/html/mbilling/cron.php alarm|alarmes (ASR, ALOC, etc.) por e-mail
NotifyClient|root|envia|120|1 * * * * php /var/www/html/mbilling/cron.php NotifyClient|e-mail de saldo baixo para CLIENTES
NotifyClientDaily|root|envia|120|59 23 * * * php /var/www/html/mbilling/cron.php NotifyClientDaily|e-mail diario de saldo para CLIENTES
massivecall|root|envia|60|* * * * * php /var/www/html/mbilling/cron.php massivecall|DISCA as campanhas de voz ativas
PhoneBooksReprocess|root|envia|60|*/3 * * * * php /var/www/html/mbilling/cron.php PhoneBooksReprocess|reprocessa agendas das campanhas com auto-reprocessar
WhatsappCampaign|root|envia|120|* * * * * php /var/www/html/mbilling/cron.php WhatsappCampaign|envia as campanhas de WhatsApp ativas
DidCheck|root|cobra|300|1 22 * * * php /var/www/html/mbilling/cron.php DidCheck|COBRA a mensalidade dos DIDs (fixrate) e LIBERA o DID de quem nao tem saldo
PlanCheck|root|cobra|300|1 23 * * * php /var/www/html/mbilling/cron.php PlanCheck|COBRA os pacotes (Ofertas) e libera quem nao tem saldo
servicescheck|root|cobra|300|8 8 * * * php /var/www/html/mbilling/cron.php servicescheck|COBRA os Servicos e cancela quem nao tem saldo
update.sh|root|bloqueada|0|30 1 * * * /var/www/html/mbilling/protected/commands/update.sh|atualizacao automatica oficial (desligada de proposito pela Comunic)
EOF
)

# grep que le a entrada toda (com pipefail, gq fecha o pipe cedo e da falso negativo)
gq() { grep -c "$@" >/dev/null; }

erro() { echo "ERRO: $*" >&2; exit 1; }
[ "$(id -u)" = "0" ] || erro "rode como root (sudo -i antes)."
[ -f "$MB/cron.php" ] || erro "nao achei $MB/cron.php."

campo() { echo "$ROTINAS" | awk -F'|' -v n="$1" -v c="$2" 'tolower($1)==tolower(n){print $c; exit}'; }
nomes() { echo "$ROTINAS" | awk -F'|' -v g="$1" 'g=="" || $3==g {print $1}'; }

# regex (grep -E) que acha a linha da rotina, ativa ou comentada
padrao() {
    case "$1" in
        clear_memory) echo 'protected/commands/clear_memory([[:space:]]|$)' ;;
        update.sh)    echo 'protected/commands/update\.sh([[:space:]]|$)' ;;
        *)            echo "cron\.php[[:space:]]+$1([[:space:]]|\$)" ;;
    esac
}

ler_crontab_root() {
    local s rc
    s=$(crontab -l 2>&1); rc=$?
    if [ $rc -ne 0 ]; then
        echo "$s" | gq -i 'no crontab' && return 0
        return 1
    fi
    printf '%s\n' "$s"
}

texto_arquivo() { if [ "$1" = root ]; then ler_crontab_root; else cat /etc/crontab 2>/dev/null; fi; }

# ATIVA | DESLIGADA(motivo) | AUSENTE
situacao() {
    local n=$1 arq p txt linha
    arq=$(campo "$n" 2); p=$(padrao "$n")
    txt=$(texto_arquivo "$arq") || { echo "ERRO-LEITURA"; return; }
    if printf '%s\n' "$txt" | grep -Ei "$p" | gq -v '^[[:space:]]*#'; then echo ATIVA; return; fi
    linha=$(printf '%s\n' "$txt" | grep -Ei "$p" | grep '^[[:space:]]*#' | head -1)
    if [ -n "$linha" ]; then
        case "$linha" in
            '#TESTE#'*)  echo "DESLIGADA(modo teste do importar-banco.sh)" ;;
            '#COMUNIC-'*) echo "DESLIGADA(customizacao Comunic)" ;;
            *)           echo "DESLIGADA(comentada)" ;;
        esac
        return
    fi
    # alguem pode ter posto no outro arquivo ou em /etc/cron.d
    if { [ "$arq" = root ] && grep -Ei "$p" /etc/crontab 2>/dev/null | gq -v '^[[:space:]]*#'; } \
       || { [ "$arq" = etc ] && ler_crontab_root | grep -Ei "$p" | gq -v '^[[:space:]]*#'; } \
       || cat /etc/cron.d/* 2>/dev/null | grep -Ei "$p" | gq -v '^[[:space:]]*#'; then
        echo "ATIVA(em outro arquivo)"; return
    fi
    echo AUSENTE
}

listar() {
    systemctl is-active --quiet cron && echo "servico cron: ativo" || echo "servico cron: PARADO (systemctl start cron)"
    echo "fuso do servidor: $(date +%Z) - horarios abaixo sao no fuso do servidor (se UTC: Brasilia = UTC - 3h)"
    echo
    printf '%-20s %-9s %-44s %-14s %s\n' ROTINA GRUPO SITUACAO QUANDO "O QUE FAZ"
    echo "$ROTINAS" | while IFS='|' read -r n arq g t linha desc; do
        printf '%-20s %-9s %-44s %-14s %s\n' "$n" "$g" "$(situacao "$n")" "$(echo "$linha" | awk '{print $1,$2,$3,$4,$5}')" "$desc"
    done
    echo
    echo "grupos: segura = so painel/infra | envia = e-mail, ligacao, WhatsApp ou fail2ban"
    echo "        cobra = debita saldo de cliente | bloqueada = nao ligar (atualizacao oficial)"
    echo "Linhas da Comunic (nao mexidas por este script):"
    ler_crontab_root | grep -E 'RecurringCredit|comunic-vigia|comunic-verificar' | sed 's/^/   /'
}

q() { mariadb "$DB" -N -B -e "$1" 2>&1; }
cfg() { q "SELECT config_value FROM pkg_configuration WHERE config_key='$1' LIMIT 1"; }

previa() {
    echo "== Previa (so leitura; nada e alterado)"
    echo
    echo "-- E-mail: $(q 'SELECT COUNT(*) FROM pkg_smtp') SMTP cadastrado(s); admin_received_email=$(cfg admin_received_email) admin_email=$(cfg admin_email)"
    echo
    echo "-- DidCheck (cobra DIDs; dias de aviso service_daytopay=$(cfg service_daytopay); charge_did_services_before_due_date=$(cfg charge_did_services_before_due_date))"
    echo "   DIDs em uso com mensalidade > 0 (vencimento = reserva + meses pagos):"
    q "SELECT CONCAT('   ',d.did,'  ',u.username,'  R\$ ',d.fixrate,'  saldo ',ROUND(u.credit,2),'  vence ',DATE(DATE_ADD(du.reservationdate, INTERVAL du.month_payed MONTH)),
              IF(DATE_ADD(du.reservationdate, INTERVAL du.month_payed MONTH) <= CURDATE(), IF(u.credit + IF(u.typepaid=1,u.creditlimit,0) >= d.fixrate,'  <- COBRARIA HOJE','  <- SEM SALDO: AVISO / LIBERA O DID'), ''))
       FROM pkg_did_use du JOIN pkg_did d ON d.id=du.id_did JOIN pkg_user u ON u.id=du.id_user
       WHERE du.status=1 AND (du.releasedate IS NULL OR du.releasedate < '1984-01-01') AND d.billingtype<>3 AND d.fixrate>0 ORDER BY 1" | head -60
    echo "   total: $(q "SELECT COUNT(*) FROM pkg_did_use du JOIN pkg_did d ON d.id=du.id_did WHERE du.status=1 AND (du.releasedate IS NULL OR du.releasedate<'1984-01-01') AND d.billingtype<>3 AND d.fixrate>0") DID(s)"
    echo
    echo "-- PlanCheck (cobra Ofertas/pacotes; planbilling_daytopay=$(cfg planbilling_daytopay))"
    q "SELECT CONCAT('   ',u.username,'  ',o.label,'  R\$ ',o.price,'  saldo ',ROUND(u.credit,2),'  vence ',DATE(DATE_ADD(ou.reservationdate, INTERVAL ou.month_payed MONTH)))
       FROM pkg_offer_use ou JOIN pkg_offer o ON o.id=ou.id_offer JOIN pkg_user u ON u.id=ou.id_user
       WHERE ou.status=1 AND (ou.releasedate IS NULL OR ou.releasedate < '1984-01-01') ORDER BY 1" | head -40
    echo "   total: $(q "SELECT COUNT(*) FROM pkg_offer_use WHERE status=1 AND (releasedate IS NULL OR releasedate<'1984-01-01')") oferta(s) em uso"
    echo
    echo "-- servicescheck (cobra Servicos)"
    echo "   $(q "SELECT CONCAT(COUNT(*),' servico(s) em uso, soma R\$ ',IFNULL(SUM(s.price),0)) FROM pkg_services_use su JOIN pkg_services s ON s.id=su.id_services WHERE su.status=1")"
    echo
    echo "-- NotifyClient: $(q "SELECT COUNT(*) FROM pkg_user WHERE credit_notification>0 AND active=1 AND credit+creditlimit<credit_notification AND email<>''") cliente(s) receberiam aviso de saldo baixo agora (delay_notifications=$(cfg delay_notifications) dia(s))"
    echo "-- NotifyClientDaily: $(q "SELECT COUNT(*) FROM pkg_user WHERE credit_notification_daily=1 AND email<>''") cliente(s) com e-mail diario de saldo"
    echo "-- alarm: $(q 'SELECT COUNT(*) FROM pkg_alarm WHERE status=1') alarme(s) ativo(s)"
    echo "-- massivecall: $(q 'SELECT COUNT(*) FROM pkg_campaign WHERE status=1 AND type=1') campanha(s) de voz ativa(s)"
    echo "-- PhoneBooksReprocess: $(q 'SELECT COUNT(*) FROM pkg_campaign WHERE status=1 AND auto_reprocess=1') campanha(s) com auto-reprocessar"
    echo "-- WhatsappCampaign: $(q 'SELECT COUNT(*) FROM pkg_campaign WHERE status=1 AND type=2') campanha(s) ativa(s); phone_number_id $( [ -n "$(cfg whatsapp_phone_number_id)" ] && echo configurado || echo 'NAO configurado (rotina so registra e sai)')"
    echo "-- cryptocurrency: metodo cryptocurrency $( [ "$(q "SELECT COUNT(*) FROM pkg_method_pay WHERE payment_method='cryptocurrency'")" -gt 0 ] 2>/dev/null && echo cadastrado || echo 'NAO cadastrado (rotina sai sem fazer nada)')"
    echo "-- didwww: chave DIDWW $( [ -n "$(cfg didww_api_key)" ] && echo configurada || echo 'vazia') ; $(q "SELECT COUNT(*) FROM pkg_did WHERE activated=0 AND reserved=1 AND description LIKE 'DIDWW orderID=%'") DID(s) aguardando"
    echo "-- SipTrace: $(q 'SELECT COUNT(*) FROM pkg_trace') captura(s) pedida(s); ngrep $(command -v ngrep >/dev/null && echo instalado || echo 'NAO instalado')"
    echo "-- failtwobanip: menu Firewall = $(q "SELECT CONCAT(SUM(action=1),' ban perm., ',SUM(action=3),' desbanir, ',SUM(action=5),' ignoreip') FROM pkg_firewall")"
    echo "   ignoreip atual do jail.local: $(grep -E '^ignoreip' /etc/fail2ban/jail.local 2>/dev/null | cut -c1-150)"
    echo "   ATENCAO: a rotina oficial troca essa linha por 127.0.0.1 + servidores + contas SIP de IP fixo"
    echo "   + itens 'IgnoreIP' do menu Firewall. Os IPs dos TRONCOS nao entram (erro no codigo oficial:"
    echo "   o laco dos troncos usa a lista errada). So roda se um admin entrou no painel ha pouco tempo."
    [ -f /etc/fail2ban/jail.d/zz-comunic.local ] && echo "   zz-comunic.local instalado (as operadoras ficam no ignoreip mesmo assim)." \
        || echo "   zz-comunic.local NAO instalado: instale antes de ligar, senao operadora pode ser banida."
    echo "-- Backup: pasta /usr/local/src/magnus/backup $( [ -d /usr/local/src/magnus/backup ] && echo "existe, $(ls /usr/local/src/magnus/backup 2>/dev/null | wc -l) arquivo(s)" || echo 'NAO existe (criar: mkdir -p /usr/local/src/magnus/backup)')"
    echo "   banco ~ $(q "SELECT ROUND(SUM(data_length+index_length)/1024/1024) FROM information_schema.TABLES WHERE table_schema='$DB'") MB ; livre em /usr/local/src: $(df -h --output=avail /usr/local/src 2>/dev/null | tail -1 | tr -d ' ')"
    echo "   ATENCAO: sem rotacao (1 arquivo por dia para sempre) e o mysqldump oficial trava as tabelas durante o dump."
}

ligar() {
    local n=$1 arq linha p txt novo wan
    arq=$(campo "$n" 2); linha=$(campo "$n" 5); p=$(padrao "$n")
    case "$(situacao "$n")" in
        ATIVA*) echo "   $n: ja estava ativa"; return 0 ;;
        ERRO-LEITURA) echo "   $n: nao consegui ler o crontab, NADA alterado"; return 1 ;;
    esac
    if [ "$n" = SipTrace ]; then
        wan=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
        [ -n "$wan" ] && linha="$linha $wan"
    fi
    txt=$(texto_arquivo "$arq") || { echo "   $n: erro de leitura, nada alterado"; return 1; }
    if printf '%s\n' "$txt" | grep -Ei "$p" | gq '^[[:space:]]*#'; then
        # descomenta so a primeira linha comentada da rotina (#TESTE#, # ou ##)
        novo=$(printf '%s\n' "$txt" | P="$p" awk '!f && /^[[:space:]]*#/ && tolower($0) ~ tolower(ENVIRON["P"]) {sub(/^[[:space:]]*#(TESTE#)?[[:space:]#]*/, ""); f=1} {print}')
        acao="descomentada"
    else
        novo=$(printf '%s\n%s\n' "$txt" "$linha"); acao="acrescentada"
    fi
    if [ "$arq" = root ]; then
        printf '%s\n' "$novo" | crontab - || { echo "   $n: crontab recusou, nada alterado"; return 1; }
    else
        printf '%s\n' "$novo" > /etc/crontab.novo && mv /etc/crontab.novo /etc/crontab
    fi
    echo "   $n: $acao -> $(situacao "$n")"
}

habilitar() {
    local lista=("$@") n g falhou=0
    echo "== Backup do cron"
    ler_crontab_root > "/root/crontab-root-antes-rotinas-$AGORA.txt" || erro "nao consegui ler o crontab do root; nada alterado."
    cp -p /etc/crontab "/root/etc-crontab-antes-rotinas-$AGORA.txt"
    echo "   /root/crontab-root-antes-rotinas-$AGORA.txt e /root/etc-crontab-antes-rotinas-$AGORA.txt"
    echo "   para voltar: crontab /root/crontab-root-antes-rotinas-$AGORA.txt ; cp /root/etc-crontab-antes-rotinas-$AGORA.txt /etc/crontab"
    echo "== Habilitando"
    for n in "${lista[@]}"; do
        g=$(campo "$n" 3)
        case "$g" in
            "") echo "   $n: rotina desconhecida"; falhou=1 ;;
            bloqueada) echo "   $n: NAO ligada (a Comunic atualiza pelo comunic/atualizar-mb8.sh)";;
            envia|cobra)
                if [ $CONFIRMO -eq 1 ]; then ligar "$n" || falhou=1
                else echo "   $n: grupo '$g' -> rode --previa e repita com --confirmo"; fi ;;
            *) ligar "$n" || falhou=1 ;;
        esac
    done
    [ "$(printf '%s\n' "${lista[@]}" | grep -ci '^backup$')" -gt 0 ] && mkdir -p /usr/local/src/magnus/backup
    systemctl is-active --quiet cron || echo "   AVISO: servico cron parado (systemctl start cron)"
    return $falhou
}

testar() {
    local dir="/root/teste-rotinas-$AGORA" pedido n g t arq rc cmd lock
    mkdir -p "$dir"
    printf '%-20s %-10s %s\n' ROTINA RESULTADO DETALHE
    for pedido in "$@"; do
        g=$(campo "$pedido" 3); t=$(campo "$pedido" 4); n=$(campo "$pedido" 1)
        if [ -z "$g" ]; then printf '%-20s %-10s %s\n' "$pedido" "?" "rotina desconhecida"; continue; fi
        if [ "$g" = bloqueada ]; then printf '%-20s %-10s %s\n' "$n" PULADA "nao se testa (atualizacao oficial)"; continue; fi
        if { [ "$g" = envia ] || [ "$g" = cobra ]; } && [ $CONFIRMO -ne 1 ]; then
            printf '%-20s %-10s %s\n' "$n" PULADA "grupo '$g': veja --previa e repita com --confirmo (execucao REAL)"; continue
        fi
        arq="$dir/$n.log"
        case "$n" in
            clear_memory) cmd="$MB/protected/commands/clear_memory" ;;
            SipTrace) cmd="php cron.php SipTrace $(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')" ;;
            *) cmd="php cron.php $n" ;;
        esac
        lock=""
        case "$n" in SummaryTablesCdr) lock=/tmp/SummaryTablesCdr.lock ;; SipTrace) lock=/tmp/siptrace.lock ;; failtwobanip) lock=/tmp/failtwobanip.lock ;; esac
        if [ -n "$lock" ]; then
            (cd "$MB" && env -i PATH=/usr/bin:/bin HOME=/root flock -n "$lock" timeout "$t" $cmd) > "$arq" 2>&1; rc=$?
        else
            (cd "$MB" && env -i PATH=/usr/bin:/bin HOME=/root timeout "$t" $cmd) > "$arq" 2>&1; rc=$?
        fi
        if grep -qiE 'PHP (Fatal|Parse) error|Uncaught|CDbException|SQLSTATE' "$arq"; then
            printf '%-20s %-10s %s\n' "$n" FALHOU "$(grep -iE 'Fatal|Uncaught|CDbException|SQLSTATE' "$arq" | head -1 | cut -c1-90)"
        elif [ $rc -eq 124 ] && [ "$n" = callchart ]; then
            printf '%-20s %-10s %s\n' "$n" OK "laco normal, interrompido apos ${t}s"
        elif [ $rc -eq 124 ]; then
            printf '%-20s %-10s %s\n' "$n" DEMOROU "passou de ${t}s (veja o log)"
        elif [ $rc -eq 1 ] && [ -n "$lock" ] && [ ! -s "$arq" ]; then
            printf '%-20s %-10s %s\n' "$n" OCUPADA "ja estava rodando pelo cron (lock $lock)"
        elif [ $rc -eq 0 ]; then
            printf '%-20s %-10s %s\n' "$n" OK "$(grep -v '^\s*$' "$arq" | tail -1 | cut -c1-90)"
        else
            printf '%-20s %-10s %s\n' "$n" "FALHOU($rc)" "$(grep -v '^\s*$' "$arq" | tail -1 | cut -c1-90)"
        fi
    done
    echo "logs: $dir (rodado com o PATH do cron: /usr/bin:/bin)"
}

# ---------------------------------------------------------------- validacao geral
NOK=0; NAV=0; NFA=0
vok()  { NOK=$((NOK+1)); printf '   OK     %s\n' "$*"; }
vav()  { NAV=$((NAV+1)); printf '   AVISO  %s\n' "$*"; }
vfa()  { NFA=$((NFA+1)); printf '   FALHA  %s\n' "$*"; }
num()  { local v; v=$(q "$1" | tail -1); [[ "$v" =~ ^[0-9]+$ ]] && echo "$v" || echo "?"; }
ast()  { timeout 15 asterisk -rx "$1" 2>/dev/null; }
COMUNIC_DIR=${COMUNIC_DIR:-/opt/mb8-comunic/comunic}
VERSAO_OFICIAL_GITHUB=8.0.0.27   # ultima migracao no GitHub oficial em 15/12/2026 (commit 806ae78)

validar() {
    echo "== 1. Servicos do sistema"
    for s in mariadb asterisk apache2 cron fail2ban firewalld ntpsec magnusbilling-dns-cache firewall-comunic; do
        if ! systemctl list-unit-files "$s.service" --no-legend 2>/dev/null | gq "^$s\.service"; then
            case "$s" in magnusbilling-dns-cache|ntpsec) vav "$s: nao instalado (opcional)";; *) vfa "$s: NAO instalado";; esac
            continue
        fi
        a=$(systemctl is-active "$s" 2>/dev/null); e=$(systemctl is-enabled "$s" 2>/dev/null)
        if [ "$a" = active ] && [ "$e" = enabled ]; then vok "$s: ativo e liga no boot"
        elif [ "$a" = active ]; then vav "$s: ativo mas NAO liga no boot ($e): systemctl enable $s"
        else vfa "$s: $a ($e): systemctl start $s"; fi
    done
    st=$(systemctl list-units --all --no-legend 'magnus-sentinel*' 2>/dev/null | awk '{print $1" "$3"/"$4}' | sed 's/^● //')
    if [ -d /opt/magnus-sentinel ]; then
        [ -n "$st" ] && echo "$st" | while read -r l; do echo "          sentinel: $l"; done
        echo "$st" | gq failed && vfa "Magnus Sentinel com unidade em falha" || vok "Magnus Sentinel instalado"
    else
        vav "Magnus Sentinel nao instalado (o updateCommand.sh oficial instala; nao e obrigatorio para chamadas)"
    fi

    echo "== 2. Servidor"
    [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ] && vok "relogio sincronizado (fuso $(date +%Z))" || vfa "relogio NAO sincronizado: timedatectl set-ntp true"
    for d in / /var; do
        u=$(df --output=pcent "$d" 2>/dev/null | tail -1 | tr -dc 0-9)
        [ -z "$u" ] && continue
        if [ "$u" -ge 90 ]; then vfa "disco $d com ${u}% usado"; elif [ "$u" -ge 75 ]; then vav "disco $d com ${u}% usado"; else vok "disco $d com ${u}% usado"; fi
    done
    m=$(free -m | awk '/^Mem:/{printf "%d", $7*100/$2}'); [ "${m:-0}" -lt 10 ] && vav "memoria disponivel ${m}%" || vok "memoria disponivel ${m}%"

    echo "== 3. Banco e versao"
    if mariadb "$DB" -e 'SELECT 1' >/dev/null 2>&1; then vok "MariaDB responde (banco $DB)"; else vfa "nao consegui consultar o banco $DB"; fi
    vb=$(cfg version | tail -1)
    vc=$(grep -oE "'[78]\.[0-9]+\.[0-9]+\.[0-9]+'" "$MB/protected/commands/UpdateMysqlCommand.php" 2>/dev/null | tr -d "'" | sort -uV | tail -1)
    if [ -n "$vc" ] && [ "$vb" = "$vc" ]; then vok "banco $vb = codigo instalado $vc"
    else vfa "banco $vb x codigo instalado $vc: migracao pendente (o atualizar-mb8.sh roda o UpdateMysql)"; fi
    [ "$vb" = "$VERSAO_OFICIAL_GITHUB" ] || vav "versao oficial mais nova no GitHub: $VERSAO_OFICIAL_GITHUB (instalado $vb) - aplicar so pelo atualizar-mb8.sh, depois de 20/12"
    for t in pkg_cdr pkg_cdr_failed pkg_cdr_archive pkg_cdr_failed_archive; do
        e=$(num "SELECT COUNT(*) FROM information_schema.TABLES WHERE table_schema='$DB' AND table_name='$t'")
        if [ "$e" = 1 ]; then vok "tabela $t existe"
        elif [[ "$t" == *_archive ]]; then vav "tabela $t nao existe (o CallArchive cria na 1a execucao)"
        else vfa "tabela $t NAO existe"; fi
    done

    echo "== 4. Painel web"
    c=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 https://127.0.0.1/mbilling/ 2>/dev/null)
    [ "$c" = 000 ] && c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://127.0.0.1/mbilling/ 2>/dev/null)
    [[ "$c" =~ ^(200|301|302)$ ]] && vok "painel responde (HTTP $c)" || vfa "painel nao responde (HTTP $c)"
    apu=$(. /etc/apache2/envvars 2>/dev/null; echo "${APACHE_RUN_USER:-www-data}")
    for d in protected/runtime assets tmp; do
        [ -d "$MB/$d" ] || continue
        sudo -u "$apu" test -w "$MB/$d" 2>/dev/null && vok "$d gravavel pelo Apache ($apu)" || vfa "$d NAO gravavel pelo Apache ($apu): chown -R $apu:$apu $MB/$d"
    done
    [ -x /usr/local/sbin/addmyip ] && vok "comandos addmyip/delmyip/releaseAll instalados (Panel IP Access)" || vav "addmyip/delmyip nao instalados (vem com o updateCommand.sh oficial; so precisa se usar restricao de IP do painel)"

    echo "== 5. Caminho da chamada (Asterisk + AGI de tarifacao)"
    if ! command -v asterisk >/dev/null || ! ast 'core show version' | gq Asterisk; then
        vfa "Asterisk nao responde ao asterisk -rx"
    else
        vok "$(ast 'core show version' | head -1 | cut -c1-60)"
        agi="$MB/resources/asterisk/mbilling.php"
        if [ -f "$agi" ]; then
            [ "$(stat -c %U "$agi")" = asterisk ] && [ -x "$agi" ] && vok "mbilling.php (AGI) existe, dono asterisk, executavel" || vfa "mbilling.php com dono/permissao errados: chown -R asterisk:asterisk $MB/resources/asterisk; chmod 500 $agi"
        else vfa "mbilling.php (AGI de tarifacao) NAO existe"; fi
        ruins=0; for f in "$MB"/resources/asterisk/*.php; do php -l "$f" >/dev/null 2>&1 || { ruins=$((ruins+1)); vfa "erro de sintaxe: $f"; }; done
        [ $ruins -eq 0 ] && vok "sintaxe dos $(ls "$MB"/resources/asterisk/*.php | wc -l) AGIs ok"
        ast 'dialplan show billing' | gq 'mbilling.php' && vok "dialplan [billing] chama o mbilling.php" || vfa "dialplan [billing] sem o AGI mbilling.php carregado"
        mods=$(ast 'module show like res_')
        if echo "$mods" | gq -E '^res_agi\.so'; then vok "modulo res_agi carregado"
        elif ast 'core show application AGI' | gq -i 'Executes an AGI'; then vok "aplicacao AGI disponivel"
        else vfa "res_agi NAO carregado: chamadas nao sao tarifadas"; fi
        echo "          realtime/odbc carregados: $(echo "$mods" | grep -oE '^res_(config_mysql|config_odbc|odbc)\.so' | tr '\n' ' ')"
        ct=$(ast 'pjsip show contacts' | grep -E '^[[:space:]]*Contact:' | grep -v '<Aor/ContactUri')
        tot=$(echo "$ct" | grep -c 'Contact:'); av=$(echo "$ct" | grep -cw 'Avail')
        [ "$tot" -gt 0 ] && vok "PJSIP: $av de $tot contatos Avail" || vav "PJSIP: nenhum contato registrado"
        echo "          por status: $(echo "$ct" | awk '{for(i=1;i<=NF;i++) if($i~/^(Avail|Unavail|NonQual|Unknown|Created|Removed|Updated|Reachable|Unreachable)$/) print $i}' | sort | uniq -c | awk '{printf "%s=%s ", $2, $1}')"
        reg=$(ast 'pjsip show registrations' | grep -cE 'Registered'); rej=$(ast 'pjsip show registrations' | grep -cE 'Rejected|Unregistered|Failed')
        [ "$rej" -eq 0 ] && vok "registros de tronco: $reg Registered" || vav "registros de tronco: $reg Registered, $rej com problema (asterisk -rx 'pjsip show registrations')"
        vok "chamadas ativas agora: $(ast 'core show channels count' | grep -o '^[0-9]* active call' | grep -o '^[0-9]*')"
    fi
    echo "   ultimo CDR atendido:  $(q 'SELECT MAX(starttime) FROM pkg_cdr' | tail -1)"
    echo "   ultimo CDR com falha: $(q 'SELECT MAX(starttime) FROM pkg_cdr_failed' | tail -1)"
    pend=$(num "SELECT (SELECT IFNULL(MAX(id),0) FROM pkg_cdr) - IFNULL((SELECT MAX(cdr_id) FROM pkg_cdr_summary_ids),0)")
    [ "$pend" != "?" ] && [ "$pend" -le 500 ] && vok "resumos (SummaryTablesCdr) em dia: $pend CDR(s) ainda nao resumido(s)" || vav "resumos atrasados: $pend CDR(s) sem resumo (veja SummaryTablesCdr no cron)"

    echo "== 6. Sintaxe de todos os comandos (protected/commands)"
    ruins=0; for f in "$MB"/protected/commands/*.php; do php -l "$f" >/dev/null 2>&1 || { ruins=$((ruins+1)); vfa "erro de sintaxe: $(basename "$f")"; }; done
    [ $ruins -eq 0 ] && vok "$(ls "$MB"/protected/commands/*.php | wc -l) comandos PHP sem erro de sintaxe"
    for f in "$MB"/protected/commands/*.sh; do [ -f "$f" ] || continue; bash -n "$f" 2>/dev/null || vfa "erro de sintaxe: $(basename "$f")"; done

    echo "== 7. Rotinas FORA do cron (manuais ou por modulo)"
    ac=$(cfg archive_call_prior_x_month | tail -1)
    echo "   CallArchive (arquivar CDR > ${ac:-?} meses): $(num "SELECT COUNT(*) FROM pkg_cdr WHERE starttime < DATE_SUB(CURDATE(), INTERVAL ${ac:-4} MONTH)") CDR(s) seriam arquivados. Manual; nao rodar antes de 20/12."
    echo "   DeleteCall (CDR de 0 s com mais de 15 dias): $(num "SELECT COUNT(*) FROM pkg_cdr WHERE sessiontime=0 AND starttime < DATE_SUB(CURDATE(), INTERVAL 15 DAY)"). Manual."
    n=$(num 'SELECT COUNT(*) FROM pkg_user WHERE disk_space > 0')
    [ "$n" = 0 ] && vok "UserDiskSpace: nenhum cliente com limite de gravacao (nao precisa de cron)" \
        || vav "UserDiskSpace: $n cliente(s) com limite de gravacao -> o oficial pede cron (ex.: 0 5 * * * php $MB/cron.php UserDiskSpace); gravacoes: $(du -sh /var/spool/asterisk/monitor 2>/dev/null | cut -f1)"
    n=$(find /usr/local/src/magnus/sounds -maxdepth 1 -type f ! -name '*.gsm' 2>/dev/null | wc -l)
    [ "$n" = 0 ] && vok "ConvertAudiotoGSM: nenhum audio para converter" || vav "ConvertAudiotoGSM: $n audio(s) nao-GSM em /usr/local/src/magnus/sounds (rodar: php cron.php ConvertAudiotoGSM)"
    n=$(num "SELECT COUNT(*) FROM pkg_refill WHERE payment=0 AND description LIKE '%Status:Aguardando ID:%'")
    echo "   EFI: $n recarga(s) aguardando confirmacao (a Efi confirma pelo webhook do painel; o comando EFI e a conferencia por varredura)"
    echo "        ultimas: $(q "SELECT CONCAT(DATE(date),' ',id_user,' R\$',credit) FROM pkg_refill WHERE payment=0 AND description LIKE '%Status:Aguardando ID:%' ORDER BY id DESC LIMIT 3" | tr '\n' ';')"
    for mp in EFI PlacetoPay; do
        n=$(num "SELECT COUNT(*) FROM pkg_method_pay WHERE payment_method LIKE '$mp' AND active=1")
        [ "$n" = 0 ] && vok "$mp: meio de pagamento nao usado (comando nao precisa rodar)" || vav "$mp: meio de pagamento ATIVO -> precisa de cron proprio para baixar pagamentos (php cron.php $mp)"
    done
    n=$(num 'SELECT COUNT(*) FROM pkg_callback WHERE status IN (1,2,4)')
    [ "$n" = 0 ] && vok "Start0800CallBack: nenhum callback pendente" || vav "Start0800CallBack: $n callback(s) pendente(s) -> so funciona com o comando rodando (cron a cada minuto)"
    n=$(num 'SELECT COUNT(*) FROM pkg_campaign WHERE status=1 AND type=0')
    [ "$n" = 0 ] && vok "Sms: nenhuma campanha de SMS ativa" || vav "Sms: $n campanha(s) de SMS ativa(s) -> precisa de cron (php cron.php Sms)"
    n=$(num "SELECT COUNT(*) FROM pkg_servers WHERE status IN (1,3,4) AND type <> 'mbilling'")
    [ "$n" = 0 ] && vok "SipProxyAccounts / ImportCdrCSV_C: servidor unico (nao se aplicam)" || vav "SipProxyAccounts / ImportCdrCSV_C: $n servidor(es) extra(s) cadastrados (proxy/escravo) -> conferir"
    n=$(num "SELECT COUNT(*) FROM information_schema.TABLES WHERE table_schema='$DB' AND table_name='pkg_ip_list_entries'")
    [ "$n" = 0 ] && vok "Firewalld (comando): tabela pkg_ip_list_entries inexistente, nao se aplica" || vav "Firewalld (comando): tabela existe com $(num 'SELECT COUNT(*) FROM pkg_ip_list_entries WHERE status=1') entrada(s) pendente(s)"
    [ -d /etc/ssmtp ] && vav "SsmtpConfig: /etc/ssmtp existe (comando so para ssmtp)" || vok "SsmtpConfig: ssmtp nao usado (nao se aplica no Debian)"
    vok "Portabilidade: comando de consulta manual (php cron.php Portabilidade usuario senha); nao roda sozinho"
    vok "UpdateMysql: so roda dentro da atualizacao (atualizar-mb8.sh)"
    vok "clear_logs.sh: NAO agendar - apaga logs, inclusive o que o fail2ban le"

    echo "== 8. E-mail"
    n=$(num 'SELECT COUNT(*) FROM pkg_smtp')
    [ "$n" -gt 0 ] 2>/dev/null && vok "SMTP cadastrado ($n)" || vfa "nenhum SMTP cadastrado: e-mails (recarga, alertas, avisos) nao saem"
    echo "   teste de envio real: bash $0 --testar-email --confirmo"

    echo "== 9. Customizacao Comunic"
    if [ -f "$COMUNIC_DIR/saude.sh" ]; then
        if out=$(bash "$COMUNIC_DIR/saude.sh" --completo 2>&1); then vok "saude.sh --completo: tudo certo"
        else vfa "saude.sh --completo apontou falhas:"; fi
        echo "$out" | grep -E '^(FALHA|AVISO)' | sed 's/^/          /'
        [ -f "$COMUNIC_DIR/conferir-producao.sh" ] && bash "$COMUNIC_DIR/conferir-producao.sh" 2>&1 | grep -E 'AVISO' | sed 's/^ */          conferir-producao: /'
    else
        vav "nao achei $COMUNIC_DIR/saude.sh (defina COMUNIC_DIR=... se o repositorio estiver em outro lugar)"
    fi
    tail -3 /var/log/mb8-comunic.log 2>/dev/null | sed 's/^/          log: /'

    echo "== 10. Rotinas do cron (resumo; detalhes em --listar)"
    echo "$ROTINAS" | while IFS='|' read -r n arq g _; do
        sit=$(situacao "$n")
        case "$g:$sit" in
            bloqueada:ATIVA*) echo "   FALHA  $n ligada (deve ficar desligada)";;
            bloqueada:*) ;;
            *:ATIVA*) ;;
            segura:*) echo "   AVISO  $n: $sit (segura, pode ligar: --habilitar $n)";;
            *) echo "   INFO   $n: $sit (grupo $g, decidir com --previa)";;
        esac
    done
    echo "   ativas: $(echo "$ROTINAS" | while IFS='|' read -r n _; do situacao "$n" | gq '^ATIVA' && printf '%s ' "$n"; done)"
    echo
    echo "== Resultado: $NOK ok, $NAV aviso(s), $NFA falha(s) nas secoes 1-9"
    [ $NFA -eq 0 ]
}

testar_email() {
    [ $CONFIRMO -eq 1 ] || erro "envia um e-mail de verdade; repita com --confirmo"
    f=/tmp/teste-email-rotinas-$AGORA.txt
    printf 'Teste de envio do MB8 (%s) em %s.\nSe chegou, o SMTP do administrador funciona.\n' "$(hostname)" "$(date)" > "$f"
    if [ -f "$MB/protected/commands/ComunicAlertCommand.php" ]; then
        (cd "$MB" && php cron.php ComunicAlert "[$(hostname)] teste de e-mail das rotinas" "$f") && echo "enviado para comunic_alert_email (ou Admin Email). Confira a caixa." || echo "FALHOU o envio (veja a mensagem acima e Configuracoes > SMTP)"
    else
        echo "ComunicAlert nao instalado; teste pelo painel: Configuracoes > SMTP > testar"
    fi
}

ACAO=--listar; CONFIRMO=0; ARGS=()
for a in "$@"; do
    case "$a" in
        --listar|--previa|--testar|--habilitar|--validar|--testar-email) ACAO=$a ;;
        --confirmo) CONFIRMO=1 ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
        seguras) mapfile -t -O "${#ARGS[@]}" ARGS < <(nomes segura) ;;
        todas) mapfile -t -O "${#ARGS[@]}" ARGS < <(nomes "" | grep -v '^update\.sh$') ;;
        *) ARGS+=("$a") ;;
    esac
done

case "$ACAO" in
    --listar) listar ;;
    --previa) previa ;;
    --validar) validar ;;
    --testar-email) testar_email ;;
    --testar) [ ${#ARGS[@]} -gt 0 ] || erro "diga quais: --testar seguras | --testar NOME..."; testar "${ARGS[@]}" ;;
    --habilitar) [ ${#ARGS[@]} -gt 0 ] || erro "diga quais: --habilitar seguras | --habilitar NOME..."; habilitar "${ARGS[@]}" ;;
esac
