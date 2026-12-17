#!/bin/bash
# Comunic - confere se as tarifas do MB7 estao no MB8 (iguais).
#
# Compara o banco do MB7 carregado no MB8 (padrao: mbilling_mb7novos, dump de 14/12/2026)
# com o mbilling. A comparacao e pelos NOMES (plano, prefixo, grupo de tronco, fornecedor,
# login do cliente), porque os ids sao diferentes nos dois bancos.
#
# Confere:
#   1. tarifas de venda (pkg_rate)          plano + prefixo + grupo de tronco
#   2. tarifas de custo (pkg_rate_provider) fornecedor + prefixo
#   3. tarifas por cliente (pkg_user_rate)  login + prefixo
#   4. prefixos (pkg_prefix)
#   5. plano de cada cliente (pkg_user.id_plan)
#
# NAO altera o mbilling nem o banco do MB7. Usa um banco de rascunho (mb_conferencia),
# apagado no fim. Detalhes completos em /root/conferencia-tarifas-AAAAMMDD-HHMM/*.tsv
#
# Uso (root):  bash conferir-tarifas-mb7-mb8.sh [banco_mb7]

set -o pipefail
A=${1:-mbilling_mb7novos}     # MB7
B=mbilling                    # MB8
T=mb_conferencia              # rascunho
OUT=/root/conferencia-tarifas-$(date +%Y%m%d-%H%M)

[ "$(id -u)" = 0 ] || { echo "rode como root (sudo -i)"; exit 1; }
mariadb -N -e "SELECT 1 FROM information_schema.SCHEMATA WHERE schema_name='$A'" | grep -q 1 \
    || { echo "banco $A nao existe no MB8 (o dump do MB7 ja foi apagado?)"; exit 1; }
mkdir -p "$OUT"
echo "MB7 = $A (carregado em $(mariadb -N -e "SELECT MIN(create_time) FROM information_schema.TABLES WHERE table_schema='$A'"))"
echo "MB8 = $B"
echo "montando a comparacao (pode levar 1-3 min)..."

mariadb -e "DROP DATABASE IF EXISTS $T; CREATE DATABASE $T CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;" || exit 1
trap 'mariadb -e "DROP DATABASE IF EXISTS '"$T"'"' EXIT

# texto normalizado para comparar entre bancos com charsets diferentes
N() { echo "CONVERT(TRIM(IFNULL($1,'')) USING utf8mb4) COLLATE utf8mb4_bin"; }

for L in a b; do
    [ $L = a ] && D=$A || D=$B
    mariadb "$T" <<SQL || { echo "ERRO ao ler $D"; exit 1; }
SET SESSION sql_mode='NO_ENGINE_SUBSTITUTION';
CREATE TABLE r$L (plano VARCHAR(60), prefixo VARCHAR(30), grupo VARCHAR(100), destino VARCHAR(60),
  venda DECIMAL(15,4), ini INT, inc INT, conexao DECIMAL(15,4), minimo INT, status INT,
  KEY k (plano, prefixo, grupo))
SELECT $(N pl.name) plano, $(N px.prefix) prefixo, $(N tg.name) grupo, $(N px.destination) destino,
       ROUND(r.rateinitial,4) venda, r.initblock ini, r.billingblock inc, ROUND(r.connectcharge,4) conexao,
       r.minimal_time_charge minimo, r.status
FROM $D.pkg_rate r JOIN $D.pkg_plan pl ON pl.id=r.id_plan JOIN $D.pkg_prefix px ON px.id=r.id_prefix
LEFT JOIN $D.pkg_trunk_group tg ON tg.id=r.id_trunk_group;

CREATE TABLE c$L (fornecedor VARCHAR(60), prefixo VARCHAR(30), custo DECIMAL(15,4), ini INT, inc INT,
  KEY k (fornecedor, prefixo))
SELECT $(N pv.provider_name) fornecedor, $(N px.prefix) prefixo, ROUND(rp.buyrate,4) custo,
       rp.buyrateinitblock ini, rp.buyrateincrement inc
FROM $D.pkg_rate_provider rp JOIN $D.pkg_provider pv ON pv.id=rp.id_provider JOIN $D.pkg_prefix px ON px.id=rp.id_prefix;

CREATE TABLE u$L (login VARCHAR(60), prefixo VARCHAR(30), venda DECIMAL(15,4), ini INT, inc INT, KEY k (login, prefixo))
SELECT $(N us.username) login, $(N px.prefix) prefixo, ROUND(ur.rateinitial,4) venda, ur.initblock ini, ur.billingblock inc
FROM $D.pkg_user_rate ur JOIN $D.pkg_user us ON us.id=ur.id_user JOIN $D.pkg_prefix px ON px.id=ur.id_prefix;

CREATE TABLE p$L (prefixo VARCHAR(30), destino VARCHAR(60), KEY k (prefixo))
SELECT $(N prefix) prefixo, $(N destination) destino FROM $D.pkg_prefix;

CREATE TABLE l$L (login VARCHAR(60), plano VARCHAR(60), ativo INT, KEY k (login))
SELECT $(N us.username) login, $(N pl.name) plano, us.active ativo
FROM $D.pkg_user us LEFT JOIN $D.pkg_plan pl ON pl.id=us.id_plan;
SQL
done

q()  { mariadb "$T" -t -e "$1"; }
qf() { local n; mariadb "$T" -B -e "$1" > "$OUT/$2.tsv"; n=$(($(wc -l < "$OUT/$2.tsv")-1)); [ $n -lt 0 ] && n=0
       [ $n -gt 0 ] && echo "      lista completa: $OUT/$2.tsv ($n linha(s))" || rm -f "$OUT/$2.tsv"; }

DIF_R="NOT (a.venda<=>b.venda AND a.ini<=>b.ini AND a.inc<=>b.inc AND a.conexao<=>b.conexao AND a.minimo<=>b.minimo AND a.status<=>b.status)"
JOIN_R="b.plano=a.plano AND b.prefixo=a.prefixo AND b.grupo=a.grupo"

echo
echo "== 1. TARIFAS DE VENDA por plano (MB7 x MB8)"
mariadb "$T" -e "
CREATE TABLE s_falta SELECT a.plano, COUNT(*) n FROM ra a LEFT JOIN rb b ON $JOIN_R WHERE b.plano IS NULL GROUP BY a.plano;
CREATE TABLE s_sobra SELECT b.plano, COUNT(*) n FROM rb b LEFT JOIN ra a ON $JOIN_R WHERE a.plano IS NULL GROUP BY b.plano;
CREATE TABLE s_dif   SELECT a.plano, COUNT(*) n FROM ra a JOIN rb b ON $JOIN_R WHERE $DIF_R GROUP BY a.plano;
CREATE TABLE s_n7 SELECT plano, COUNT(*) n FROM ra GROUP BY plano;
CREATE TABLE s_n8 SELECT plano, COUNT(*) n FROM rb GROUP BY plano;
CREATE TABLE s_pl SELECT plano FROM s_n7 UNION SELECT plano FROM s_n8;"
q "SELECT p.plano, IFNULL(x.n,0) mb7, IFNULL(y.n,0) mb8, IFNULL(f.n,0) faltam_no_mb8, IFNULL(d.n,0) valor_diferente,
          IFNULL(s.n,0) so_no_mb8,
          CASE WHEN IFNULL(f.n,0)+IFNULL(d.n,0)=0 THEN 'OK' ELSE 'CONFERIR' END situacao
   FROM s_pl p LEFT JOIN s_n7 x USING(plano) LEFT JOIN s_n8 y USING(plano) LEFT JOIN s_falta f USING(plano)
   LEFT JOIN s_dif d USING(plano) LEFT JOIN s_sobra s USING(plano)
   ORDER BY situacao='OK', p.plano"
echo "   amostra das que FALTAM no MB8:"
q "SELECT a.plano, a.prefixo, a.destino, a.grupo, a.venda, a.ini, a.inc FROM ra a LEFT JOIN rb b ON $JOIN_R WHERE b.plano IS NULL ORDER BY a.plano, a.prefixo LIMIT 15"
qf "SELECT a.* FROM ra a LEFT JOIN rb b ON $JOIN_R WHERE b.plano IS NULL ORDER BY a.plano, a.prefixo" venda-faltam-no-mb8
echo "   amostra com VALOR DIFERENTE (MB7 -> MB8):"
q "SELECT a.plano, a.prefixo, a.grupo, CONCAT(a.venda,' -> ',b.venda) venda, CONCAT(a.ini,'/',a.inc,' -> ',b.ini,'/',b.inc) blocos,
          CONCAT(a.status,' -> ',b.status) status FROM ra a JOIN rb b ON $JOIN_R WHERE $DIF_R ORDER BY a.plano, a.prefixo LIMIT 15"
qf "SELECT a.plano, a.prefixo, a.grupo, a.destino, a.venda venda_mb7, b.venda venda_mb8, a.ini ini_mb7, b.ini ini_mb8, a.inc inc_mb7, b.inc inc_mb8,
           a.conexao conexao_mb7, b.conexao conexao_mb8, a.minimo minimo_mb7, b.minimo minimo_mb8, a.status status_mb7, b.status status_mb8
    FROM ra a JOIN rb b ON $JOIN_R WHERE $DIF_R ORDER BY a.plano, a.prefixo" venda-diferentes
qf "SELECT b.* FROM rb b LEFT JOIN ra a ON $JOIN_R WHERE a.plano IS NULL ORDER BY b.plano, b.prefixo" venda-so-no-mb8
q "SELECT 'chaves repetidas (mesmo plano+prefixo+grupo mais de 1 vez)' item,
          (SELECT COUNT(*) FROM (SELECT 1 FROM ra GROUP BY plano,prefixo,grupo HAVING COUNT(*)>1) x) mb7,
          (SELECT COUNT(*) FROM (SELECT 1 FROM rb GROUP BY plano,prefixo,grupo HAVING COUNT(*)>1) y) mb8"

echo
echo "== 2. TARIFAS DE CUSTO por fornecedor"
JOIN_C="b.fornecedor=a.fornecedor AND b.prefixo=a.prefixo"
DIF_C="NOT (a.custo<=>b.custo AND a.ini<=>b.ini AND a.inc<=>b.inc)"
mariadb "$T" -e "
CREATE TABLE c_falta SELECT a.fornecedor, COUNT(*) n FROM ca a LEFT JOIN cb b ON $JOIN_C WHERE b.fornecedor IS NULL GROUP BY a.fornecedor;
CREATE TABLE c_dif   SELECT a.fornecedor, COUNT(*) n FROM ca a JOIN cb b ON $JOIN_C WHERE $DIF_C GROUP BY a.fornecedor;
CREATE TABLE c_n7 SELECT fornecedor, COUNT(*) n FROM ca GROUP BY fornecedor;
CREATE TABLE c_n8 SELECT fornecedor, COUNT(*) n FROM cb GROUP BY fornecedor;
CREATE TABLE c_fo SELECT fornecedor FROM c_n7 UNION SELECT fornecedor FROM c_n8;"
q "SELECT p.fornecedor, IFNULL(x.n,0) mb7, IFNULL(y.n,0) mb8, IFNULL(f.n,0) faltam_no_mb8, IFNULL(d.n,0) valor_diferente,
          CASE WHEN IFNULL(f.n,0)+IFNULL(d.n,0)=0 THEN 'OK' ELSE 'CONFERIR' END situacao
   FROM c_fo p LEFT JOIN c_n7 x USING(fornecedor) LEFT JOIN c_n8 y USING(fornecedor) LEFT JOIN c_falta f USING(fornecedor)
   LEFT JOIN c_dif d USING(fornecedor) ORDER BY situacao='OK', p.fornecedor"
qf "SELECT a.* FROM ca a LEFT JOIN cb b ON $JOIN_C WHERE b.fornecedor IS NULL ORDER BY 1,2" custo-faltam-no-mb8
qf "SELECT a.fornecedor, a.prefixo, a.custo custo_mb7, b.custo custo_mb8, a.ini ini_mb7, b.ini ini_mb8, a.inc inc_mb7, b.inc inc_mb8
    FROM ca a JOIN cb b ON $JOIN_C WHERE $DIF_C ORDER BY 1,2" custo-diferentes

echo
echo "== 3. TARIFAS POR CLIENTE (pkg_user_rate)"
JOIN_U="b.login=a.login AND b.prefixo=a.prefixo"
q "SELECT (SELECT COUNT(*) FROM ua) mb7, (SELECT COUNT(*) FROM ub) mb8,
          (SELECT COUNT(*) FROM ua a LEFT JOIN ub b ON $JOIN_U WHERE b.login IS NULL) faltam_no_mb8,
          (SELECT COUNT(*) FROM ua a JOIN ub b ON $JOIN_U WHERE NOT (a.venda<=>b.venda AND a.ini<=>b.ini AND a.inc<=>b.inc)) valor_diferente"
qf "SELECT a.*, b.venda venda_mb8 FROM ua a LEFT JOIN ub b ON $JOIN_U
    WHERE b.login IS NULL OR NOT (a.venda<=>b.venda AND a.ini<=>b.ini AND a.inc<=>b.inc) ORDER BY 1,2" cliente-tarifas-conferir

echo
echo "== 4. PREFIXOS"
q "SELECT (SELECT COUNT(*) FROM pa) mb7, (SELECT COUNT(*) FROM pb) mb8,
          (SELECT COUNT(DISTINCT a.prefixo) FROM pa a LEFT JOIN pb b ON b.prefixo=a.prefixo WHERE b.prefixo IS NULL) faltam_no_mb8"
qf "SELECT a.* FROM pa a LEFT JOIN pb b ON b.prefixo=a.prefixo WHERE b.prefixo IS NULL ORDER BY 1" prefixos-faltam-no-mb8

echo
echo "== 5. PLANO DE CADA CLIENTE (login presente nos dois)"
q "SELECT a.login, a.plano plano_mb7, b.plano plano_mb8, b.ativo ativo_mb8 FROM la a JOIN lb b ON b.login=a.login
   WHERE NOT (a.plano<=>b.plano) ORDER BY b.ativo DESC, a.login LIMIT 40"
qf "SELECT a.login, a.plano plano_mb7, b.plano plano_mb8, a.ativo ativo_mb7, b.ativo ativo_mb8 FROM la a JOIN lb b ON b.login=a.login
    WHERE NOT (a.plano<=>b.plano) ORDER BY 1" clientes-plano-diferente
q "SELECT COUNT(*) clientes_ativos_com_plano_sem_tarifa_no_mb8 FROM lb WHERE ativo=1 AND plano<>'' AND plano NOT IN (SELECT DISTINCT plano FROM rb)"

echo
echo "Pronto. Se as secoes 1 a 4 estiverem com 'OK' / zero em 'faltam' e 'valor_diferente', as tarifas do MB7 estao no MB8."
echo "Lembrete: a comparacao e contra o dump de 14/12 ($A). Tarifa mudada no MB7 depois disso nao aparece aqui."
