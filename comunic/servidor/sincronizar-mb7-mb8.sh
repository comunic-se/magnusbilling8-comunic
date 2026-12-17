#!/bin/bash
# sincronizar-mb7-mb8.sh - leva para o MB8 tudo o que esta no MB7, mantendo o que e do MB8.
#
# Regra: o MB7 vence em cadastro e operacao (clientes, SIP, DIDs e destinos, troncos,
# grupos, fornecedores, prefixos, tarifas, recargas, CDRs).
# Fica do MB8: colunas que so existem no MB8 (plan_type, recurring_value, webrtc...),
# pkg_recurring_credit, recargas [RC-...], pkg_configuration, SMTP, servidores, modulos,
# metodos de pagamento, providertech dos troncos (pjsip) e os troncos DATORA-IN*.
# Saldo = saldo do MB7 - consumo feito no MB8 (CDRs do proprio MB8).
#
# Uso:
#   bash sincronizar-mb7-mb8.sh                     PREVIA: copia mbilling -> mbilling_teste e sincroniza a copia
#   bash sincronizar-mb7-mb8.sh --aplicar           backup do mbilling e sincroniza o mbilling de verdade
#   --dump /root/mb7-XXXX.sql.gz                    recarrega mbilling_mb7novos a partir de um dump novo do MB7
set -eo pipefail

A=mbilling_mb7novos      # copia do MB7
W=mb7sync                # banco de trabalho (mapas e tabelas temporarias)
MODO=previa; DUMP=""
while [ $# -gt 0 ]; do
  case "$1" in
    --aplicar) MODO=aplicar ;;
    --dump) DUMP="$2"; shift ;;
    *) echo "Opcao desconhecida: $1"; exit 1 ;;
  esac
  shift
done

TS=$(date +%Y%m%d-%H%M%S)
LOG=/root/sync-mb7-mb8-$MODO-$TS.log
exec > >(tee -a "$LOG") 2>&1

q(){ mariadb -N -B -e "SET SESSION group_concat_max_len=100000000; SET SESSION sql_mode='NO_ENGINE_SUBSTITUTION'; SET SESSION FOREIGN_KEY_CHECKS=0; $1"; }
passo(){ echo; echo "== $(date '+%H:%M:%S') $*"; }
# dump do mbilling com ate 5 tentativas (rotinas do MB8 recriam tabelas como pkg_firewall e quebram o dump)
dump_mb8(){
  local i
  for i in 1 2 3 4 5; do
    if mariadb-dump --single-transaction --quick --routines --triggers mbilling > "$1"; then return 0; fi
    echo "   dump falhou (tentativa $i), tentando de novo em 20 s..."; sleep 20
  done
  return 1
}
temcol(){ [ -n "$(q "SELECT 1 FROM information_schema.COLUMNS WHERE TABLE_SCHEMA='$1' AND TABLE_NAME='$2' AND COLUMN_NAME='$3'")" ]; }
temtab(){ [ -n "$(q "SELECT 1 FROM information_schema.TABLES WHERE TABLE_SCHEMA='$1' AND TABLE_NAME='$2'")" ]; }

# colunas comuns MB7 x alvo (sem id), com crase, separadas por virgula
cols(){
  q "SELECT GROUP_CONCAT(CONCAT('\`',a.COLUMN_NAME,'\`') ORDER BY a.ORDINAL_POSITION)
     FROM information_schema.COLUMNS a
     JOIN information_schema.COLUMNS b ON b.TABLE_SCHEMA='$B' AND b.TABLE_NAME=a.TABLE_NAME AND b.COLUMN_NAME=a.COLUMN_NAME
     WHERE a.TABLE_SCHEMA='$A' AND a.TABLE_NAME='$1' AND a.COLUMN_NAME<>'id'"
}
# tira colunas de uma lista: sem "lista" col1 col2 ...
sem(){
  local L=",$1,"; shift
  for c in "$@"; do L=${L//,\`$c\`,/,}; done
  L=${L#,}; echo "${L%,}"
}

# mapa por chave natural (so chaves unicas dos dois lados): cria $W.m_T(id7,id8)
mapa(){
  local T=$1 K=$2
  q "DROP TABLE IF EXISTS $W.m_$T;
     CREATE TABLE $W.m_$T (id7 BIGINT PRIMARY KEY, id8 BIGINT, KEY(id8))
     SELECT a.id id7, b.id id8 FROM $A.\`$T\` a JOIN $B.\`$T\` b ON a.\`$K\`=b.\`$K\`
     WHERE a.\`$K\` IN (SELECT \`$K\` FROM $A.\`$T\` GROUP BY \`$K\` HAVING COUNT(*)=1)
       AND b.\`$K\` IN (SELECT \`$K\` FROM $B.\`$T\` GROUP BY \`$K\` HAVING COUNT(*)=1)"
}

# copia a tabela do MB7 para $W.s_T e traduz os ids estrangeiros pelos mapas: stage T "col:tabela ..." [filtro]
stage(){
  local T=$1 FKS=$2 FILTRO=${3:-1}
  q "DROP TABLE IF EXISTS $W.s_$T; CREATE TABLE $W.s_$T SELECT * FROM $A.\`$T\` WHERE $FILTRO"
  q "ALTER TABLE $W.s_$T ADD _id8 BIGINT NULL, ADD _idnovo BIGINT NULL, ADD INDEX(_id8)$(temcol $A "$T" id && echo ', ADD INDEX(id)')"
  local fk col m
  for fk in $FKS; do
    col=${fk%%:*}; m=${fk##*:}
    temcol $A "$T" "$col" || continue
    q "UPDATE $W.s_$T s JOIN $W.m_$m m ON m.id7=s.\`$col\` SET s.\`$col\`=m.id8 WHERE m.id7<>m.id8"
  done
}

# grava no alvo: linhas com _id8 sao atualizadas; sem _id8 sao inseridas (mantem o id do MB7 se estiver livre)
# aplica T "colunas que nao atualiza" [1=atualiza|0=so insere]
aplica(){
  local T=$1 NOUPD=$2 UPD=${3:-1} CI CU SET nu=0 ni
  CI=$(cols "$T"); CU=$(sem "$CI" $NOUPD)
  if [ "$UPD" = 1 ] && [ -n "$CU" ]; then
    SET=$(echo "$CU" | tr ',' '\n' | sed 's/.*/t.&=s.&/' | paste -sd,)
    nu=$(q "UPDATE $B.\`$T\` t JOIN $W.s_$T s ON t.id=s._id8 SET $SET; SELECT ROW_COUNT()")
  fi
  q "SET @n:=(SELECT GREATEST(IFNULL((SELECT MAX(id) FROM $B.\`$T\`),0), IFNULL((SELECT MAX(id) FROM $W.s_$T),0)));
     UPDATE $W.s_$T s SET s._idnovo = IF(EXISTS(SELECT 1 FROM $B.\`$T\` t WHERE t.id=s.id), (@n:=@n+1), s.id)
     WHERE s._id8 IS NULL ORDER BY s.id"
  ni=$(q "INSERT INTO $B.\`$T\` (id,$CI) SELECT _idnovo,$CI FROM $W.s_$T WHERE _id8 IS NULL; SELECT ROW_COUNT()")
  q "CREATE TABLE IF NOT EXISTS $W.m_$T (id7 BIGINT PRIMARY KEY, id8 BIGINT, KEY(id8));
     INSERT IGNORE INTO $W.m_$T SELECT id, _id8 FROM $W.s_$T WHERE _id8 IS NOT NULL;
     INSERT IGNORE INTO $W.m_$T SELECT id, _idnovo FROM $W.s_$T WHERE _id8 IS NULL"
  printf '   %-24s atualizados: %8s   novos: %8s\n' "$T" "$nu" "$ni"
}

porchave(){   # porchave T chave "FKs" "nao-atualizar" [filtro]
  local T=$1 K=$2 FKS=$3 NOUPD=$4 FILTRO=${5:-1}
  mapa "$T" "$K"
  stage "$T" "$FKS" "$FILTRO"
  q "UPDATE $W.s_$T s JOIN $W.m_$T m ON m.id7=s.id SET s._id8=m.id8"
  aplica "$T" "$NOUPD"
}

# ------------------------------------------------------------------------------------------
passo "Modo: $MODO   (log: $LOG)"

if [ -n "$DUMP" ]; then
  passo "Recarregando $A a partir de $DUMP"
  gzip -t "$DUMP"
  q "DROP DATABASE IF EXISTS $A; CREATE DATABASE $A"
  zcat "$DUMP" | mariadb "$A"
fi
temtab $A pkg_user || { echo "ERRO: banco $A nao existe ou esta vazio. Use --dump."; exit 1; }
echo "MB7 (copia): ultimo CDR em $(q "SELECT MAX(starttime) FROM $A.pkg_cdr")"

LIVRE=$(df --output=avail -BG /var/lib/mysql | tail -1 | tr -dc 0-9)
echo "Espaco livre: ${LIVRE}G"
[ "$LIVRE" -ge 8 ] || { echo "ERRO: menos de 8 GB livres"; exit 1; }

if [ "$MODO" = previa ]; then
  B=mbilling_teste
  passo "Copiando mbilling -> $B (o mbilling NAO e alterado)"
  dump_mb8 /root/mbilling-para-teste.sql || { echo "ERRO: nao consegui copiar o mbilling"; exit 1; }
  q "DROP DATABASE IF EXISTS $B; CREATE DATABASE $B"
  mariadb "$B" < /root/mbilling-para-teste.sql
  rm -f /root/mbilling-para-teste.sql
else
  B=mbilling
  passo "Backup do mbilling"
  BK=/root/mb8-antes-sync-$TS.sql.gz
  dump_mb8 /root/mb8-antes-sync-$TS.sql || { echo "ERRO: backup falhou. Nada feito."; exit 1; }
  gzip /root/mb8-antes-sync-$TS.sql
  gzip -t "$BK"
  [ "$(stat -c %s "$BK")" -gt 10000000 ] || { echo "ERRO: backup pequeno demais"; exit 1; }
  echo "Backup OK: $BK ($(du -h "$BK" | cut -f1))"
fi

TRG=$(q "SELECT GROUP_CONCAT(CONCAT(EVENT_OBJECT_TABLE,'.',TRIGGER_NAME)) FROM information_schema.TRIGGERS
         WHERE TRIGGER_SCHEMA='mbilling' AND EVENT_OBJECT_TABLE IN
         ('pkg_refill','pkg_user','pkg_sip','pkg_did','pkg_did_destination','pkg_rate','pkg_trunk')")
if [ "$TRG" != "NULL" ] && [ -n "$TRG" ]; then
  echo "ATENCAO: o MB8 tem triggers nessas tabelas: $TRG"
  [ "$MODO" = aplicar ] && { echo "ERRO: confira os triggers antes de aplicar. Nada feito."; exit 1; }
fi

N8=$(q "SELECT COUNT(*) FROM $B.pkg_cdr")
[ "$N8" -lt 100000 ] || { echo "ERRO: $B.pkg_cdr ja tem $N8 CDRs - parece ja sincronizado. Nada feito."; exit 1; }

q "DROP DATABASE IF EXISTS $W; CREATE DATABASE $W"
q "CREATE TABLE $W.antes SELECT id, username, credit FROM $B.pkg_user"

passo "Fornecedores, grupos de tronco, planos, prefixos"
porchave pkg_provider     provider_name "" ""
porchave pkg_trunk_group  name          "" ""
porchave pkg_plan         name          "" ""
porchave pkg_prefix       prefix        "" "" "prefix REGEXP '^[0-9]+\$'"

passo "Troncos (fica do MB8: providertech e os DATORA-IN*)"
PT=$(q "SELECT providertech FROM $B.pkg_trunk GROUP BY providertech ORDER BY COUNT(*) DESC LIMIT 1")
echo "   providertech dos troncos novos: $PT"
q "DROP TABLE IF EXISTS $W.m_pkg_trunk;
   CREATE TABLE $W.m_pkg_trunk (id7 BIGINT PRIMARY KEY, id8 BIGINT, KEY(id8))
   SELECT a.id id7, b.id id8 FROM $A.pkg_trunk a JOIN $B.pkg_trunk b ON b.id=a.id AND b.trunkcode=a.trunkcode"
q "INSERT IGNORE INTO $W.m_pkg_trunk
   SELECT a.id, b.id FROM $A.pkg_trunk a JOIN $B.pkg_trunk b ON b.trunkcode=a.trunkcode
   WHERE a.id NOT IN (SELECT id7 FROM (SELECT id7 FROM $W.m_pkg_trunk) x)
     AND b.id NOT IN (SELECT id8 FROM (SELECT id8 FROM $W.m_pkg_trunk) y)
     AND a.trunkcode IN (SELECT trunkcode FROM $A.pkg_trunk GROUP BY trunkcode HAVING COUNT(*)=1)
     AND b.trunkcode IN (SELECT trunkcode FROM $B.pkg_trunk GROUP BY trunkcode HAVING COUNT(*)=1)"
stage pkg_trunk "id_provider:pkg_provider" "trunkcode NOT LIKE 'DATORA-IN%'"
q "UPDATE $W.s_pkg_trunk s JOIN $W.m_pkg_trunk m ON m.id7=s.id SET s._id8=m.id8"
aplica pkg_trunk "providertech"
q "UPDATE $B.pkg_trunk t JOIN $W.s_pkg_trunk s ON t.id=s._idnovo SET t.providertech='$PT' WHERE s._id8 IS NULL"
if temcol $A pkg_trunk failover_trunk; then
  q "UPDATE $B.pkg_trunk t JOIN $W.s_pkg_trunk s ON t.id=COALESCE(s._id8,s._idnovo)
     JOIN $W.m_pkg_trunk m ON m.id7=s.failover_trunk SET t.failover_trunk=m.id8"
fi

passo "Troncos dentro dos grupos"
stage pkg_trunk_group_trunk "id_trunk_group:pkg_trunk_group id_trunk:pkg_trunk"
CG=$(cols pkg_trunk_group_trunk)
n=$(q "INSERT INTO $B.pkg_trunk_group_trunk ($CG) SELECT $CG FROM $W.s_pkg_trunk_group_trunk s
       WHERE NOT EXISTS (SELECT 1 FROM $B.pkg_trunk_group_trunk t WHERE t.id_trunk_group=s.id_trunk_group AND t.id_trunk=s.id_trunk);
       SELECT ROW_COUNT()")
printf '   %-24s novos: %s\n' pkg_trunk_group_trunk "$n"

passo "Clientes (saldo = MB7 - consumo no MB8)"
q "DROP TABLE IF EXISTS $W.m_pkg_user;
   CREATE TABLE $W.m_pkg_user (id7 BIGINT PRIMARY KEY, id8 BIGINT, KEY(id8))
   SELECT a.id id7, b.id id8 FROM $A.pkg_user a JOIN $B.pkg_user b ON b.username=a.username"
q "INSERT IGNORE INTO $W.m_pkg_user
   SELECT a.id, b.id FROM $A.pkg_user a JOIN $B.pkg_user b ON b.id=a.id
   WHERE a.id NOT IN (SELECT id7 FROM (SELECT id7 FROM $W.m_pkg_user) x)
     AND b.id NOT IN (SELECT id8 FROM (SELECT id8 FROM $W.m_pkg_user) y)
     AND b.username NOT IN (SELECT username FROM $A.pkg_user)"
echo "   Logins que mudam (MB8 -> MB7):"
mariadb -t -e "SELECT b.id, b.username login_mb8, a.username login_mb7 FROM $A.pkg_user a
  JOIN $W.m_pkg_user m ON m.id7=a.id JOIN $B.pkg_user b ON b.id=m.id8 WHERE a.username<>b.username"
stage pkg_user "id_user:pkg_user id_plan:pkg_plan"
q "UPDATE $W.s_pkg_user s JOIN $W.m_pkg_user m ON m.id7=s.id SET s._id8=m.id8"
aplica pkg_user ""
echo "   (o saldo final e gravado no fim, depois dos CDRs)"

passo "Contas SIP e DIDs"
porchave pkg_sip name "id_user:pkg_user id_trunk_group:pkg_trunk_group" ""
porchave pkg_did did  "id_user:pkg_user" ""

passo "Destinos dos DIDs (igual ao MB7, SIP/ -> PJSIP/)"
stage pkg_did_destination "id_did:pkg_did id_user:pkg_user id_sip:pkg_sip"
q "UPDATE $W.s_pkg_did_destination SET destination=CONCAT('PJSIP/',SUBSTRING(destination,5)) WHERE destination LIKE 'SIP/%'"
q "UPDATE $W.s_pkg_did_destination s JOIN $B.pkg_did_destination t ON t.id=s.id AND t.id_did=s.id_did SET s._id8=t.id"
aplica pkg_did_destination ""
n=$(q "DELETE FROM $B.pkg_did_destination
       WHERE id_did IN (SELECT id_did FROM $W.s_pkg_did_destination)
         AND id NOT IN (SELECT COALESCE(_id8,_idnovo) FROM $W.s_pkg_did_destination);
       SELECT ROW_COUNT()")
printf '   %-24s removidos (nao existem no MB7): %s\n' pkg_did_destination "$n"

for T in pkg_did_use pkg_did_history; do
  stage $T "id_did:pkg_did id_user:pkg_user"
  if temcol $A $T id_did; then
    q "UPDATE $W.s_$T s JOIN $B.$T t ON t.id=s.id AND t.id_did=s.id_did SET s._id8=t.id"
  else
    q "UPDATE $W.s_$T s JOIN $B.$T t ON t.id=s.id SET s._id8=t.id"
  fi
  aplica $T ""
done

passo "Tarifas de venda e de custo"
stage pkg_rate "id_plan:pkg_plan id_prefix:pkg_prefix id_trunk_group:pkg_trunk_group"
n=$(q "DELETE FROM $W.s_pkg_rate WHERE id_prefix NOT IN (SELECT id FROM $B.pkg_prefix); SELECT ROW_COUNT()")
echo "   tarifas ignoradas (prefixo invalido): $n"
q "ALTER TABLE $W.s_pkg_rate ADD INDEX(id_plan,id_prefix)"
q "UPDATE $W.s_pkg_rate s JOIN $B.pkg_rate t ON t.id_plan=s.id_plan AND t.id_prefix=s.id_prefix SET s._id8=t.id"
aplica pkg_rate ""
if temtab $A pkg_rate_provider; then
  stage pkg_rate_provider "id_provider:pkg_provider id_prefix:pkg_prefix"
  q "DELETE FROM $W.s_pkg_rate_provider WHERE id_prefix NOT IN (SELECT id FROM $B.pkg_prefix)"
  q "UPDATE $W.s_pkg_rate_provider s JOIN $B.pkg_rate_provider t ON t.id_provider=s.id_provider AND t.id_prefix=s.id_prefix SET s._id8=t.id"
  aplica pkg_rate_provider ""
fi

passo "Recargas do MB7 (as [RC-...] do MB8 ficam)"
stage pkg_refill "id_user:pkg_user"
q "UPDATE $W.s_pkg_refill s JOIN $B.pkg_refill t ON t.id=s.id SET s._id8=t.id"
aplica pkg_refill "" 0

if [ "$MODO" = aplicar ]; then
  passo "Pausando o SummaryTablesCdr (lock) durante CDRs e resumos"
  exec 9>/tmp/SummaryTablesCdr.lock
  flock 9
fi

TRGF=/root/triggers-cdr-$B-$TS.sql
mariadb-dump --no-create-info --no-data --triggers --skip-opt "$B" pkg_cdr pkg_cdr_failed > "$TRGF"
TRGS=$(q "SELECT GROUP_CONCAT(TRIGGER_NAME) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA='$B' AND EVENT_OBJECT_TABLE IN ('pkg_cdr','pkg_cdr_failed')")
restaura_triggers(){
  [ "$TRGS" = "NULL" ] || [ -z "$TRGS" ] && return 0
  echo "   recriando triggers: $TRGS"
  mariadb "$B" < "$TRGF" && TRGS=""
}
if [ "$TRGS" != "NULL" ] && [ -n "$TRGS" ]; then
  passo "Desligando os triggers dos CDRs durante a copia: $TRGS (copia em $TRGF)"
  trap 'restaura_triggers' EXIT
  for t in ${TRGS//,/ }; do q "DROP TRIGGER $B.\`$t\`"; done
fi
CDRMAX7=$(q "SELECT IFNULL(MAX(id),0) FROM $A.pkg_cdr")
FAILMAX7=$(q "SELECT IFNULL(MAX(id),0) FROM $A.pkg_cdr_failed")

for T in pkg_cdr pkg_cdr_failed; do
  passo "$T: historico do MB7"
  MAX7=$(q "SELECT IFNULL(MAX(id),0) FROM $A.$T")
  MAX8=$(q "SELECT IFNULL(MAX(id),0) FROM $B.$T")
  OFF=$(( MAX7 > MAX8 ? MAX7 : MAX8 ))
  n=$(q "UPDATE $B.$T SET id=id+$OFF WHERE id<=$MAX7 ORDER BY id DESC; SELECT ROW_COUNT()")
  echo "   registros do MB8 renumerados (+$OFF): $n"
  C=$(cols $T); SEL=""; JOIN=""
  for c in ${C//,/ }; do
    nome=${c//\`/}
    case $nome in
      id_user) m=pkg_user ;; id_plan) m=pkg_plan ;; id_trunk) m=pkg_trunk ;;
      id_did) m=pkg_did ;; id_prefix) m=pkg_prefix ;; *) m="" ;;
    esac
    if [ -n "$m" ]; then
      SEL="$SEL,COALESCE(m_$nome.id8,a.$c)"; JOIN="$JOIN LEFT JOIN $W.m_$m m_$nome ON m_$nome.id7=a.$c"
    else
      SEL="$SEL,a.$c"
    fi
  done
  n=$(q "INSERT INTO $B.$T (id,$C) SELECT a.id$SEL FROM $A.$T a $JOIN; SELECT ROW_COUNT()")
  echo "   CDRs do MB7 inseridos: $n"
done

passo "Triggers de volta"
restaura_triggers
trap - EXIT
echo "   triggers agora: $(q "SELECT GROUP_CONCAT(TRIGGER_NAME) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA='$B' AND EVENT_OBJECT_TABLE IN ('pkg_cdr','pkg_cdr_failed')")"

passo "Saldo final = saldo do MB7 - consumo feito no MB8 (CDRs do MB8, inclusive os de agora)"
n=$(q "UPDATE $B.pkg_user t
       JOIN $W.m_pkg_user m ON m.id8=t.id
       JOIN $A.pkg_user a ON a.id=m.id7
       LEFT JOIN (SELECT id_user, SUM(sessionbill) c FROM $B.pkg_cdr WHERE id > $CDRMAX7 GROUP BY id_user) k ON k.id_user=t.id
       SET t.credit = a.credit - IFNULL(k.c,0); SELECT ROW_COUNT()")
echo "   saldos gravados: $n"

passo "Resumos do painel (historico do MB7 + ponteiro do SummaryTablesCdr)"
for S in $(q "SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA='$A' AND TABLE_NAME LIKE 'pkg_cdr_summary%' AND TABLE_NAME<>'pkg_cdr_summary_ids'"); do
  temtab $B "$S" || { echo "   $S nao existe no MB8 - pulado"; continue; }
  CS=$(q "SELECT GROUP_CONCAT(CONCAT('\`',a.COLUMN_NAME,'\`') ORDER BY a.ORDINAL_POSITION) FROM information_schema.COLUMNS a
          JOIN information_schema.COLUMNS b ON b.TABLE_SCHEMA='$B' AND b.TABLE_NAME=a.TABLE_NAME AND b.COLUMN_NAME=a.COLUMN_NAME
          WHERE a.TABLE_SCHEMA='$A' AND a.TABLE_NAME='$S'")
  n=$(q "DELETE FROM $B.$S; INSERT INTO $B.$S ($CS) SELECT $CS FROM $A.$S; SELECT ROW_COUNT()")
  printf '   %-30s %s linhas do MB7\n' "$S" "$n"
done
if temtab $B pkg_cdr_summary_ids; then
  q "UPDATE $B.pkg_cdr_summary_ids SET cdr_id=$CDRMAX7 WHERE cdr_id>0;
     UPDATE $B.pkg_cdr_summary_ids SET cdr_falide_id=$FAILMAX7 WHERE cdr_falide_id>0"
  echo "   ponteiro: cdr_id=$CDRMAX7 cdr_falide_id=$FAILMAX7 (o cron so soma CDRs do MB8 e novos)"
fi

if [ "$MODO" = aplicar ]; then
  flock -u 9
  passo "Gerando PJSIP e recarregando"
  bash /opt/mb8-comunic/comunic/gerar-pjsip.sh || echo "   FALHA no PJSIP: rode bash /opt/mb8-comunic/comunic/gerar-pjsip.sh"
fi

# ------------------------------------------------------------------------------------------
passo "CONFERENCIA ($B)"
for T in pkg_user pkg_sip pkg_did pkg_did_destination pkg_trunk pkg_trunk_group pkg_provider pkg_plan pkg_prefix pkg_rate pkg_rate_provider pkg_refill pkg_cdr pkg_cdr_failed; do
  temtab $A $T || continue
  printf '   %-22s MB7: %9s   MB8 agora: %9s\n' $T "$(q "SELECT COUNT(*) FROM $A.$T")" "$(q "SELECT COUNT(*) FROM $B.$T")"
done
echo
echo "Saldo total: MB7 $(q "SELECT ROUND(SUM(credit),2) FROM $A.pkg_user") | MB8 antes $(q "SELECT ROUND(SUM(credit),2) FROM $W.antes") | MB8 agora $(q "SELECT ROUND(SUM(credit),2) FROM $B.pkg_user")"
echo
echo "Clientes ainda diferentes do MB7 (login, plano, ativo, saldo):"
mariadb -t -e "SELECT b.username, a.username login_mb7, a.id_plan p7, b.id_plan p8, a.active at7, b.active at8, ROUND(a.credit,2) saldo7, ROUND(b.credit,2) saldo8
  FROM $A.pkg_user a JOIN $W.m_pkg_user m ON m.id7=a.id JOIN $B.pkg_user b ON b.id=m.id8
  LEFT JOIN $W.m_pkg_plan mp ON mp.id7=a.id_plan
  WHERE a.username<>b.username OR NOT(COALESCE(mp.id8,a.id_plan)<=>b.id_plan) OR NOT(a.active<=>b.active) OR ABS(a.credit-b.credit)>=0.01"
echo
echo "Tarifas por plano DAT:"
mariadb -t -e "SELECT p.name, COUNT(r.id) tarifas FROM $B.pkg_plan p LEFT JOIN $B.pkg_rate r ON r.id_plan=p.id WHERE p.name LIKE '%DAT%' GROUP BY p.id"

if [ "$MODO" = previa ]; then
  passo "Informacoes para a etapa final (PJSIP e resumos)"
  grep -n -i -E 'pjsip|reload|cron.php|yiic' /opt/mb8-comunic/comunic/importar-novos.sh 2>/dev/null | head -20 || true
  echo "-- pkg_cdr_summary_ids:"
  mariadb -t -e "SELECT * FROM mbilling.pkg_cdr_summary_ids" || true
  echo "-- crontab (resumos/cron.php):"
  crontab -l 2>/dev/null | grep -v '^#' | grep -i -E 'summary|cron.php|recurring' || true
  echo
  echo "PREVIA concluida. O mbilling NAO foi alterado. Resultado no banco $B. Log: $LOG"
else
  echo
  echo "APLICADO no mbilling. Backup: $BK   Log: $LOG"
fi
