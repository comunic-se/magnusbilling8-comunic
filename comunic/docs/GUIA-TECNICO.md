# Guia técnico — customizações Comunic no MagnusBilling 8

Documento de referência para a base de conhecimento: **o que foi feito, por que foi feito
assim, como funciona e como validar cada parte pela linha de comando no servidor.**

- Repositório: `comunic-se/magnusbilling8-comunic` (clonado no servidor em `/opt/mb8-comunic`)
- Painel instalado: `/var/www/html/mbilling`
- Base oficial: MagnusBilling 8 (banco 8.0.0.16 na criação da customização)
- Documentação oficial do MagnusBilling: <https://github.com/magnussolution/magnusbilling>
- Histórico das versões: [../../CHANGELOG.md](../../CHANGELOG.md)

> Todos os comandos deste guia são para rodar **como root no servidor do MB8**.
> Os comandos marcados como **somente leitura** podem ser rodados a qualquer momento, inclusive
> na produção. Os que alteram algo estão sinalizados.

Atalhos usados nos exemplos:

```bash
MB=/var/www/html/mbilling
REPO=/opt/mb8-comunic
```

---

## Sumário

1. [Contexto e objetivo](#1-contexto-e-objetivo)
2. [Como foi pensado (decisões de projeto)](#2-como-foi-pensado-decisões-de-projeto)
3. [Mapa da solução](#3-mapa-da-solução)
4. [Validação geral em 1 minuto](#4-validação-geral-em-1-minuto)
5. [Tipo de plano e valor recorrente (cadastro do usuário)](#5-tipo-de-plano-e-valor-recorrente)
6. [Configurações novas](#6-configurações-novas)
7. [Relatório Consumo por Plano](#7-relatório-consumo-por-plano)
8. [Recarga recorrente mensal](#8-recarga-recorrente-mensal)
9. [E-mails (financeiro e alertas técnicos)](#9-e-mails-financeiro-e-alertas-técnicos)
10. [Telas novas (frontend)](#10-telas-novas-frontend)
11. [Regras do 55 no dialplan](#11-regras-do-55-no-dialplan)
12. [Vigia (autocorreção a cada 5 minutos)](#12-vigia)
13. [Atualização do MagnusBilling com conferência](#13-atualização-do-magnusbilling-com-conferência)
14. [Instalação, migração e importação](#14-instalação-migração-e-importação)
15. [Rotina operacional](#15-rotina-operacional)
16. [Desfazer e recuperar](#16-desfazer-e-recuperar)
17. [Referência: arquivos, logs e estado no servidor](#17-referência-arquivos-logs-e-estado-no-servidor)

---

## 1. Contexto e objetivo

Antes da customização, o financeiro fazia todo mês um **"Ajuste de Saldo" manual** para cada
cliente, devolvendo o saldo ao valor do plano contratado, e montava à mão a lista do que cada
cliente devia (quem passou do plano ficou com saldo negativo).

A customização automatiza isso:

1. Cada cliente passa a ter **Tipo de plano** (Minutos, Franquia ou Ilimitado) e **Valor recorrente**.
2. No **dia configurado** (padrão 20), a rotina faz um **backup dos saldos** às 00:00 e, às 00:30,
   **completa o saldo** de cada cliente ativo até o valor recorrente.
3. O financeiro recebe por e-mail o **Relatório de Recarga** com o **valor a pagar** de cada cliente
   (quanto o saldo ficou negativo; o Plano Ilimitado nunca paga excedente).
4. A mesma regra aparece no painel em **Relatórios > Consumo por Plano**, com exportação CSV.

Junto com isso vieram as ferramentas para **migrar do MB7 para o MB8** e para **manter a customização
de pé quando o MagnusBilling oficial é atualizado**.

---

## 2. Como foi pensado (decisões de projeto)

| Decisão | Por quê | Consequência prática |
|---|---|---|
| **Nenhum arquivo oficial é alterado.** Tudo entra em arquivos novos | A atualização oficial sobrescreve os arquivos oficiais. A primeira versão (pacote v11) alterava `User.php`, `UserController.php`, `Configuration.php` e `permissions.php` e se perdia a cada atualização | Atualizar o MB não apaga a customização. O `aplicar.sh` ainda devolve o original se encontrar a v11 no servidor |
| **Mecanismo oficial de overrides** (`protected/config/overrides.php` + `protected/models/overrides/*OR.php`) | O próprio `BaseController` do MagnusBilling troca o model por `<Nome>OR` quando o módulo está listado. É um ponto de extensão previsto pelo fabricante | `UserOR` e `ConfigurationOR` estendem as classes oficiais só no que precisamos |
| **Frontend sem recompilar o Sencha** (`custom/mb8-custom.js` carregado depois do `app.js`) | Recompilar o Ext JS exige o Sencha Cmd e o resultado seria sobrescrito na atualização | Só uma linha `<script>` é acrescentada ao `index.html` |
| **Acréscimos mínimos** em 3 arquivos oficiais (`index.html`, `pt_BR.js`, `zii.php`) | Não há outro jeito de carregar o JS e as traduções | Esses acréscimos somem numa atualização; o **vigia** recoloca em até 5 min |
| **Setup do banco idempotente e fora do controle de versão oficial** (`PlanConsumptionSetup`) | Mexer em `pkg_configuration.version` conflitaria com o `UpdateMysql` oficial | Pode rodar quantas vezes quiser; só cria o que falta |
| **Recarga = completar até o recorrente**, não somar o recorrente | É o que o financeiro fazia à mão: o mês começa com o saldo cheio e as ligações descontam | `recarga = max(0, recorrente − saldo)` |
| **Duas etapas: backup 00:00, recarga 00:30** | Dá 30 min para alguém conferir o backup e, se precisar, desligar a recarga | Se o backup não puder ser gravado, **ninguém** é recarregado |
| **Idempotência por mês** (marca `[RC-AAAAMM]` + chave única `id_user + month` + `SELECT … FOR UPDATE`) | Rodar duas vezes, cron duplicado ou servidor reiniciado não pode recarregar em dobro | Cada cliente recebe no máximo uma recarga recorrente por mês |
| **Saldo atualizado de forma atômica** (`credit = credit + valor`) | Uma ligação em andamento pode debitar ao mesmo tempo | Nenhum débito de chamada é perdido |
| **Foto da recarga** (`pkg_recurring_credit`) | O relatório de meses passados precisa do saldo **no momento** da recarga, não do saldo de hoje | Tela e e-mail usam a mesma regra (`PlanConsumption`) e os mesmos números |
| **Horário de Brasília**, qualquer que seja o fuso do servidor | O servidor pode estar em UTC | O `PlanConsumptionSetup` converte 00:00/00:30 de Brasília para o fuso do servidor no crontab |
| **Dia da recarga entre 1 e 28** | Todo mês tem esses dias | Se o servidor estiver fora do ar no dia, a rotina roda no dia seguinte (a partir do dia configurado) |
| **Atualização automática oficial desligada**, trocada por conferência semanal | Uma atualização às 01:30 sem conferência poderia quebrar a customização perto do dia da recarga | Atualizar é manual (ou `--auto` só quando 100% compatível), com backup e teste |
| **Campos de plano só para administrador** | Cliente e revenda não podem mudar o próprio plano nem o valor recorrente | `UserOR::getAttributes()` remove os campos na leitura e na gravação para não-admin |
| **Migração seletiva do MB7** em vez de copiar o banco inteiro | O MB7 tinha muito lixo (provedores, troncos e servidores antigos) | `migrar-dados.sh` traz só o pertinente; depois da virada, `importar-novos.sh` traz só o que é novo |

---

## 3. Mapa da solução

```text
                    /opt/mb8-comunic  (git clone deste repositório)
                           │
          comunic/aplicar.sh  copia os arquivos do comunic/MANIFEST
                           ▼
/var/www/html/mbilling ────────────────────────────────────────────────────────
  index.html ──(+1 linha)──► custom/mb8-custom.js ──► campos no cadastro + tela Consumo por Plano
  protected/config/overrides.php ──► models/overrides/UserOR.php, ConfigurationOR.php
  protected/controllers/PlanConsumptionController.php ─┐
  protected/models/PlanConsumption.php  (regra única) ◄┴── protected/commands/RecurringCreditCommand.php
  protected/components/FinanceReportMailer.php  (e-mail com anexo, SMTP do admin)
  protected/commands/PlanConsumptionSetupCommand.php  (banco, menu, configurações, cron)
  protected/commands/ComunicAlertCommand.php  (alertas técnicos)
────────────────────────────────────────────────────────────────────────────────
MariaDB mbilling:  pkg_user.plan_type, pkg_user.recurring_value, pkg_recurring_credit,
                   pkg_configuration (4 chaves novas), pkg_module 'planconsumption'
Asterisk:          extensions_magnus.conf [billing] → regras do 55
crontab do root:   RecurringCredit (2 linhas), vigia (*/5), conferência semanal (seg 07:10)
```

Arquivos copiados para o painel (lista oficial em [`comunic/MANIFEST`](../MANIFEST)):

| Arquivo | Função |
|---|---|
| `custom/mb8-custom.js` | telas (campos do usuário e Consumo por Plano) |
| `protected/config/overrides.php` | liga os overrides dos módulos `user` e `configuration` |
| `protected/models/overrides/UserOR.php` | valida e protege `plan_type` / `recurring_value` |
| `protected/models/overrides/ConfigurationOR.php` | valida as 4 configurações novas |
| `protected/models/PlanConsumption.php` | regra do relatório e da recarga, CSV |
| `protected/controllers/PlanConsumptionController.php` | tela e exportação (somente admin) |
| `protected/components/FinanceReportMailer.php` | e-mail com anexos |
| `protected/commands/RecurringCreditCommand.php` | rotina `backup` / recarga / `agora` / `dryrun` |
| `protected/commands/PlanConsumptionSetupCommand.php` | instala banco, menu, configurações e cron |
| `protected/commands/ComunicAlertCommand.php` | alerta técnico por e-mail |

---

## 4. Validação geral em 1 minuto

**Somente leitura.** É a primeira coisa a rodar em qualquer suspeita de problema.

```bash
cat /var/www/html/mbilling/custom/APLICADO.txt        # commit aplicado, data, versão do banco, saude=ok
bash /opt/mb8-comunic/comunic/saude.sh --completo      # conferência completa (inclui dryrun)
bash /opt/mb8-comunic/comunic/compat.sh                # compatibilidade da instalação atual
git -C /opt/mb8-comunic log --oneline -1               # commit que está no clone
tail -30 /var/log/mb8-comunic.log                      # o que vigia/aplicar/atualizar fizeram
```

Resultado esperado do `saude.sh --completo`: todas as linhas `OK` e `Resultado: 0 falha(s)`.

| Linha do `saude.sh` | O que confere |
|---|---|
| arquivos da customização presentes | todos os arquivos do `MANIFEST` existem no painel (`AVISO diferentes do repositorio` = houve `git pull` sem `aplicar.sh`) |
| index.html carrega custom/mb8-custom.js | a linha `<script>` está no `index.html` |
| traduções presentes | `'Recurring value'` em `pt_BR.js` e `zii.php` |
| dialplan: regras do 55 | regras no arquivo **e** carregadas no Asterisk |
| colunas plan_type e recurring_value | colunas em `pkg_user` |
| tabela pkg_recurring_credit | tabela das fotos da recarga |
| menu Relatórios > Consumo por Plano | `pkg_module` com `module='planconsumption'` |
| crontab: 2 linhas RecurringCredit | backup + recarga agendados |
| atualização automática oficial desligada | linha `update.sh` comentada |
| (completo) sintaxe PHP / HTTP 200 / dryrun | arquivos PHP válidos, JS servido pelo Apache, rotina simula sem erro |

O `compat.sh` termina com código `0` (compatível), `2` (compatível, mas arquivos oficiais de que
dependemos mudaram desde a última versão validada) ou `1` (incompatível).

---

## 5. Tipo de plano e valor recorrente

### Como funciona

- `PlanConsumptionSetup` cria em `pkg_user`:
  - `plan_type VARCHAR(20) NULL` → `minutes` | `franchise` | `unlimited` | `consumption` | `NULL` (sem plano)
  - **Plano de Consumo** (`consumption`, desde 17/12/2026): valor recorrente sempre 0 (o `UserOR`
    grava 0). O cliente consome em saldo negativo — exige Pós-pago (`typepaid=1`) com
    `creditlimit > 0`, senão o AGI bloqueia no saldo 0. No dia 20 a rotina recarrega `|saldo|`
    (saldo volta a 0); saldo ≥ 0 → recarga 0 (só registra). Valor a pagar = `|saldo|`.
  - `recurring_value DECIMAL(15,4) NOT NULL DEFAULT 0`
  - índice `idx_pkg_user_plan_type`
- `overrides.php` lista `User`; o `BaseController` oficial passa a usar `UserOR` nas requisições
  do módulo `user`.
- `UserOR`:
  - `rules()`: `recurring_value` numérico ≥ 0; `plan_type` dentro da lista (ou vazio);
  - `getAttributes()`: se a sessão **não** é de administrador, remove os dois campos da leitura **e**
    da gravação → cliente e revenda não veem nem alteram;
  - `beforeSave()`: vazio vira `0` / `NULL`.
- Na tela: Clientes > Usuários > aba Geral, campos "Tipo de plano" e "Valor recorrente"; colunas
  opcionais na lista.
- Preenchimento em massa: `comunic/importar-planos.sh` (seção 14).

### Como validar

```bash
# colunas e índice (somente leitura)
mariadb mbilling -e "SHOW COLUMNS FROM pkg_user WHERE Field IN ('plan_type','recurring_value');"
mariadb mbilling -e "SHOW INDEX FROM pkg_user WHERE Key_name='idx_pkg_user_plan_type';"

# override ligado e arquivos válidos
cat $MB/protected/config/overrides.php | grep models
php -l $MB/protected/models/overrides/UserOR.php
grep -c getOverrideModel $MB/protected/components/BaseController.php   # > 0 = mecanismo oficial presente

# distribuição dos planos nos grupos da recarga (troque 3 pelos grupos configurados)
mariadb mbilling -t -e "
SELECT COALESCE(plan_type,'(sem plano)') plano, COUNT(*) clientes, SUM(active=1) ativos,
       ROUND(SUM(recurring_value),2) soma_recorrente
FROM pkg_user WHERE id_group IN (3) GROUP BY plan_type;"

# clientes ATIVOS que NÃO vão receber a recarga (sem plano ou recorrente 0)
mariadb mbilling -t -e "
SELECT username, firstname, plan_type, recurring_value FROM pkg_user
WHERE id_group IN (3) AND active=1 AND (plan_type IS NULL OR (recurring_value<=0 AND plan_type<>'consumption'));"

# valores inválidos (não deveria retornar nada)
mariadb mbilling -e "SELECT id, username, plan_type FROM pkg_user
WHERE plan_type IS NOT NULL AND plan_type NOT IN ('minutes','franchise','unlimited','consumption');"
```

Teste de permissão (no painel): entre com um login de **cliente** ou **revenda** e abra o próprio
cadastro — os campos de plano não podem aparecer. Entre como admin e eles aparecem.

---

## 6. Configurações novas

### Como funciona

Criadas por `PlanConsumptionSetup` em `pkg_configuration` (grupo `global`) e editadas em
Configurações > Configuração. `ConfigurationOR::checkConfg()` valida:

| Chave | Título no painel | Padrão | Validação |
|---|---|---|---|
| `finance_email` | E-mail do financeiro | vazio (= Admin Email) | e-mails separados por `;` ou `,` |
| `recurring_credit_groups` | Grupos da recarga recorrente | `3` | IDs numéricos separados por vírgula |
| `recurring_credit_day` | Dia da recarga recorrente | `20` | 1 a 28 |
| `comunic_alert_email` | E-mail de alertas técnicos | vazio (= Admin Email) | e-mails |

### Como validar

```bash
mariadb mbilling -t -e "SELECT config_key, config_value FROM pkg_configuration
WHERE config_key IN ('finance_email','recurring_credit_groups','recurring_credit_day','comunic_alert_email','admin_email','version');"

# nomes dos grupos configurados (confira se são mesmo os grupos de cliente)
mariadb mbilling -t -e "SELECT id, name, id_user_type FROM pkg_group_user ORDER BY id;"

# SMTP do admin (usado por todos os e-mails da customização)
mariadb mbilling -t -e "SELECT host, port, username, encryption FROM pkg_smtp WHERE id_user=1;"
```

Teste da validação (no painel): tente gravar `recurring_credit_day = 31` ou um e-mail inválido — deve
recusar a gravação com erro de opção inválida (`ERROR: Invalid option`).

---

## 7. Relatório Consumo por Plano

### Como funciona

- Menu **Relatórios > Consumo por Plano** (`pkg_module.module = 'planconsumption'`), criado pelo
  `PlanConsumptionSetup` e liberado (leitura) para **todos os grupos de administrador**
  (`pkg_group_user.id_user_type = 1`). O controller também recusa quem não é admin.
- Filtros: mês (`AAAA-MM`), tipo de plano, usuário/nome. Sem mês informado: ciclo atual a partir do
  dia da recarga; antes disso, o ciclo anterior.
- Uma linha por cliente dos grupos configurados que tem tipo de plano:

| Coluna | Regra |
|---|---|
| saldo | saldo no momento da recarga (mês já recarregado: foto em `pkg_recurring_credit`; mês atual ainda não recarregado: saldo de agora = **previsão**) |
| recarga | `max(0, recorrente − saldo)` (saldo negativo: recorrente + dívida; saldo ≥ recorrente: 0) |
| valor a pagar | Minutos/Franquia: quanto o saldo ficou negativo; **Ilimitado: sempre 0** |
| situação | `done` recarregado · `planned` previsto · `skipped` inativo/bloqueado ou recorrente 0 |

- A regra está **num lugar só**: `PlanConsumption::cycleRows()`. A tela, a exportação CSV e o e-mail
  do dia 20 usam a mesma função, então os números batem.
- CSV: UTF-8 com BOM, separador `;`, CRLF; textos que começam com `= + - @` ganham apóstrofo
  (proteção contra fórmula no Excel).

Exemplos da regra:

| Plano | Recorrente | Saldo | Recarga | Valor a pagar |
|---|---|---|---|---|
| Minutos | 49,90 | 30,00 | 19,90 | 0,00 |
| Franquia | 100,00 | −150,45 | 250,45 | 150,45 |
| Ilimitado | 300,00 | −950,00 | 1250,00 | 0,00 |
| Franquia | 100,00 | 120,00 | 0,00 | 0,00 |

### Como validar

```bash
# menu e quais grupos enxergam (somente leitura)
mariadb mbilling -t -e "
SELECT m.id, m.module, g.id id_grupo, g.name grupo, gm.action
FROM pkg_module m JOIN pkg_group_module gm ON gm.id_module=m.id
JOIN pkg_group_user g ON g.id=gm.id_group WHERE m.module='planconsumption';"

# grupos de administrador que AINDA não têm o menu (não deveria retornar nada)
mariadb mbilling -t -e "
SELECT g.id, g.name FROM pkg_group_user g WHERE g.id_user_type=1 AND NOT EXISTS (
 SELECT 1 FROM pkg_group_module gm JOIN pkg_module m ON m.id=gm.id_module
 WHERE m.module='planconsumption' AND gm.id_group=g.id);"
# se retornar algum grupo:  cd $MB && php cron.php PlanConsumptionSetup

# o mesmo conteúdo da tela, pela linha de comando (previsão do mês, não grava nada)
cd $MB && php cron.php RecurringCredit dryrun | sed -n '/=== Relatorio_de_Recarga/,$p'

# fotos de um mês já recarregado (troque AAAAMM)
mariadb mbilling -t -e "
SELECT u.username, rc.plan_type, rc.recurring_value, rc.credit_before saldo, rc.refill recarga,
       IF(rc.plan_type='unlimited',0,GREATEST(0,-rc.credit_before)) valor_a_pagar
FROM pkg_recurring_credit rc JOIN pkg_user u ON u.id=rc.id_user
WHERE rc.month='AAAAMM' ORDER BY rc.plan_type, u.username;"
```

No painel: o total da coluna "recarga" da tela deve bater com o total do CSV exportado e com a soma
de `refill` em `pkg_recurring_credit` do mês.

---

## 8. Recarga recorrente mensal

### Como funciona

Comando: `php /var/www/html/mbilling/cron.php RecurringCredit [modo]`

| Modo | Quando | O que faz |
|---|---|---|
| `backup` | cron 00:00 (Brasília) | grava `backup_saldo_antes_recarga_AAAAMM_<data-hora>.csv` com o saldo de **todos** os usuários dos grupos e a RECARGA PREVISTA; manda ao financeiro. **Não altera saldo** |
| *(sem modo)* | cron 00:30 (Brasília) | confere o backup do dia (se não houver, gera na hora; se não conseguir gravar, **aborta sem recarregar**), recarrega e manda o Relatório de Recarga + backup |
| `agora` | manual | backup + recarga **na hora**, em qualquer dia do mês, mostrando o andamento na tela. Continua uma vez por mês por cliente |
| `dryrun` | manual / `saude.sh --completo` | mostra o backup e o relatório previstos. **Não grava nem envia nada** |

Regras da recarga (00:30):

1. Só age **a partir** do dia configurado (`recurring_credit_day`). Antes disso: "nothing to do".
2. Elegível = usuário dos grupos configurados, **ativo** (`active = 1`), com tipo de plano e
   `recurring_value > 0`, e **sem** recarga com a marca `[RC-AAAAMM]` no mês.
3. Para cada elegível, em uma transação:
   - trava a linha (`SELECT credit … FOR UPDATE`) e confere de novo se já há `[RC-AAAAMM]`;
   - calcula `recarga = max(0, recorrente − saldo)`;
   - grava em `pkg_refill` (Faturamento > Recargas) a descrição
     `Crédito recorrente MM/AAAA - <plano> (Valor recorrente X) [RC-AAAAMM]` — inclusive quando a recarga é 0;
   - grava a foto em `pkg_recurring_credit` (chave única `id_user + month`);
   - soma no saldo de forma atômica: `UPDATE pkg_user SET credit = credit + valor`.
4. Recarga > 0: manda o e-mail padrão de recarga ao cliente (modelo do MagnusBilling) e roda
   `ServicesProcess::checkIfServiceToPayAfterRefill` (serviços pendentes).
5. Inativo/bloqueado: ignorado até ser reativado; se reativado depois do dia, recebe na próxima
   execução diária do mês.
6. Se o servidor ficou fora do ar no dia 20, o cron do dia 21 faz as duas etapas (sempre "a partir do dia").

Arquivos gerados: `/var/www/html/mbilling/protected/runtime/recurring_credit/`
- `backup_saldo_antes_recarga_AAAAMM_AAAAMMDD-HHMMSS.csv`
  (`CLIENTE;NOME;GRUPO;STATUS;TIPO DE PAGAMENTO;LIMITE DE CRÉDITO;TIPO DE PLANO;VALOR RECORRENTE;SALDO ANTES DA RECARGA;RECARGA PREVISTA` + linha TOTAL)
- `Relatorio_de_Recarga-DDMMAAAA_HHMMSS.csv` (enviado como `Relatorio_de_Recarga-DDMMAAAA.csv`)
  (`Cliente;tipo de plano;valor recorrente;saldo;recarga;valor a pagar`)

### Como validar — antes do dia (somente leitura)

```bash
bash $REPO/comunic/conferir-producao.sh            # checklist: NTP, fuso, e-mail, SMTP, crontab, clientes sem plano, ajustes manuais
bash $REPO/comunic/conferir-producao.sh --previa   # + /root/previa-relatorio-recarga.csv (é o que a rotina vai lançar)

# agendamento (horário do servidor = 00:00/00:30 de Brasília)
crontab -l | grep RecurringCredit
timedatectl | grep -E 'Time zone|synchronized'
php -r 'echo date_default_timezone_get(), PHP_EOL;'      # deve ser o mesmo fuso do sistema

# simulação completa
cd $MB && php cron.php RecurringCredit dryrun | less
```

### Como validar — depois da rotina (somente leitura)

```bash
M=$(date +%Y%m)    # mês da rotina, ex.: 202612

# arquivos e log da rotina
ls -lt $MB/protected/runtime/recurring_credit/ | head
ls $MB/protected/runtime/ | grep -i recurring        # log do comando (MagnusLog)
grep -i "RECURRING CREDIT\|EMAIL" $MB/protected/runtime/*ecurring*.log | tail -20

# quantos foram recarregados e quanto
mariadb mbilling -t -e "SELECT COUNT(*) clientes, ROUND(SUM(refill),2) total_recarga,
  SUM(refill=0) com_recarga_zero FROM pkg_recurring_credit WHERE month='$M';"

# a soma em pkg_refill tem de bater com a de pkg_recurring_credit
mariadb mbilling -t -e "SELECT COUNT(*) lancamentos, ROUND(SUM(credit),2) total
  FROM pkg_refill WHERE description LIKE '%[RC-$M]%';"

# NENHUMA recarga duplicada (não deveria retornar nada)
mariadb mbilling -t -e "SELECT id_user, COUNT(*) FROM pkg_refill
  WHERE description LIKE '%[RC-$M]%' GROUP BY id_user HAVING COUNT(*)>1;"

# elegíveis que ficaram SEM recarga (não deveria retornar nada; troque 3 pelos grupos)
mariadb mbilling -t -e "SELECT u.username FROM pkg_user u WHERE u.id_group IN (3) AND u.active=1
  AND u.plan_type IS NOT NULL AND u.recurring_value>0 AND NOT EXISTS (
  SELECT 1 FROM pkg_recurring_credit rc WHERE rc.id_user=u.id AND rc.month='$M');"

# saldo de quem foi recarregado agora deve estar perto do recorrente (menos as ligações desde a recarga)
mariadb mbilling -t -e "SELECT u.username, rc.credit_before, rc.refill, u.recurring_value, u.credit saldo_atual
  FROM pkg_recurring_credit rc JOIN pkg_user u ON u.id=rc.id_user WHERE rc.month='$M' LIMIT 20;"
```

### Recarga manual / teste (ALTERA saldos)

```bash
cd $MB && php cron.php RecurringCredit agora
```

Use para recarregar fora do dia (por exemplo, se o servidor estava fora do ar e não dá para esperar
o cron). Respeita a marca `[RC-AAAAMM]`: quem já recebeu no mês não recebe de novo.

### Testes automatizados (SOMENTE em VM — alteram clientes e saldos)

| Script | Resultado esperado |
|---|---|
| `bash comunic/testes/testar-cenarios.sh` | 52 verificações, **0 FALHOU** (precisa do Mailpit e do faketime) |
| `bash comunic/testes/testar-100-cenarios.sh` | **100 de 100 OK** (regra do financeiro, relatório em `/root/relatorio-100-cenarios.csv`) |
| `bash comunic/testes/simular-base-vm.sh` | **0 FALHOU** (sorteia plano/saldo de todos os clientes e confere um a um) |

Os scripts se recusam a rodar se houver troncos ativos e pedem o nome da máquina (`_guarda-vm.sh`).
Montagem da VM: [VM-HyperV-teste.md](VM-HyperV-teste.md).

---

## 9. E-mails (financeiro e alertas técnicos)

### Como funciona

- `FinanceReportMailer` envia HTML com anexos usando o **SMTP do admin** (`pkg_smtp` com `id_user = 1`).
  Recusa SMTP vazio ou o padrão `mail.magnusbilling.com`. O componente `Mail` oficial não aceita anexos,
  por isso a classe própria.
- Destinatários do financeiro: `finance_email`; vazio → `admin_email`.
- Alertas técnicos (`ComunicAlert`, usado por vigia e atualização): `comunic_alert_email`; vazio → `admin_email`.
- Se o e-mail falhar, a rotina **não para**: registra `EMAIL NOT SENT` no log e os arquivos ficam em
  `protected/runtime/recurring_credit/`.

| E-mail | Quando | Anexos |
|---|---|---|
| Backup de segurança - saldo antes da recarga MM/AAAA | 00:00 do dia | backup |
| Relatório da recarga recorrente MM/AAAA | 00:30 do dia | Relatório de Recarga + backup |
| ERRO no backup / recarga NÃO executada | se o backup não puder ser gravado | — |
| customização Comunic restaurada automaticamente | o vigia corrigiu algo | — |
| URGENTE … customização Comunic com falha | o vigia não conseguiu corrigir (no máximo a cada 6 h) | — |
| nova versão oficial - <veredito> | conferência semanal encontrou pacote novo | relatório no corpo |

### Como validar

```bash
# ENVIA um e-mail de teste para o endereço de alertas técnicos
cd $MB && php cron.php ComunicAlert "Teste de alerta Comunic" "Teste enviado pela linha de comando."

# envios e falhas registrados
grep -h "email\|EMAIL" $MB/protected/runtime/*ecurring*.log | tail
grep ALERTA /var/log/mb8-comunic.log | tail
```

---

## 10. Telas novas (frontend)

### Como funciona

- `custom/mb8-custom.js` é carregado pelo `index.html` **depois** do `app.js` compilado
  (`<script src="custom/mb8-custom.js?v=AAAAMMDDHHMM">`; o `?v=` força o navegador a baixar a versão nova).
- Ele espera o login (sem limite de tempo) e, quando as classes do Ext JS existem, faz override de
  `MBilling.view.user.Form` / `List` (campos e colunas) e define o módulo `planConsumption`
  (model, store, controller, form e lista).
- As traduções pt_BR entram por `comunic/traducoes/mesclar.php`, que acrescenta um bloco
  `// mb8-custom:` em `resources/locale/pt_BR.js` e `resources/locale/php/pt_BR/zii.php`.
- O `compat.sh` confere se o `app.js` de cada tema selecionável ainda tem as classes usadas
  (`MBilling.view.user.Form`, `Ext.ux.panel.Module`, `moneyfield`, …).

### Como validar

```bash
grep -n "mb8-custom.js" $MB/index.html
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1/mbilling/custom/mb8-custom.js   # 200
grep -c "Recurring value" $MB/resources/locale/pt_BR.js $MB/resources/locale/php/pt_BR/zii.php
php -l $MB/resources/locale/php/pt_BR/zii.php
```

No navegador: sair, entrar e **Ctrl+F5**. No console do navegador (F12) deve aparecer
`[mb8-custom] customizacoes carregadas.`

---

## 11. Regras do 55 no dialplan

### Como funciona

Número fixo discado com DDD (10 dígitos) ou com 0 na frente (11 dígitos) ganha o `55` antes de ir
para o billing. As regras ficam no contexto `[billing]` do `/etc/asterisk/extensions_magnus.conf`,
um arquivo **oficial** que a atualização pode sobrescrever:

```text
exten => _ZZXXXXXXXX,1,Goto(billing,55${EXTEN},1)
exten => _0ZZXXXXXXXX,1,Goto(billing,55${EXTEN:1},1)
```

`garantir_regras55` (em `comunic/lib/comum.sh`, chamado pelo `aplicar.sh` e portanto pelo vigia)
recoloca as regras no fim do `[billing]` se faltarem e faz `dialplan reload`. Para evitar alerta falso,
a conferência no Asterisk tenta 3 vezes com 5 s de intervalo.

### Como validar

```bash
grep -n "ZZXXXXXXXX" /etc/asterisk/extensions_magnus.conf
asterisk -rx "dialplan show billing" | grep ZZXXXXXXXX     # as 2 regras carregadas
```

---

## 12. Vigia

### Como funciona

- Cron do root a cada 5 min: `flock -n /run/lock/mb8-comunic-vigia.lock bash /opt/mb8-comunic/comunic/vigia.sh # comunic-vigia`
- Roda `saude.sh --quieto`. Se estiver tudo certo, sai.
- Se faltar algo: registra no log, roda `aplicar.sh --silencioso`, confere de novo e manda e-mail
  ("restaurada automaticamente" ou "URGENTE", este no máximo a cada 6 h).
- **Não mexe** entre 00:00 e 01:00 de Brasília no dia da recarga.
- Backups das correções automáticas: `/root/mb8-custom-backup-auto-*` (os 10 mais recentes), separados
  dos manuais.

### Como validar

```bash
crontab -l | grep comunic-vigia
tail -50 /var/log/mb8-comunic.log            # linhas "vigia:" = algo foi corrigido
ls -1dt /root/mb8-custom-backup-auto-* 2>/dev/null | head -3   # se houver muitos recentes, algo está sendo desfeito repetidamente
bash $REPO/comunic/vigia.sh; echo "codigo $?"  # 0 = nada a corrigir (ALTERA se encontrar falha: reaplica)
```

Se o log mostrar o vigia corrigindo a mesma coisa a cada 5 min, rode `bash $REPO/comunic/saude.sh`
para ver a linha `FALHA` (exemplo real: em 13/11/2026 o cron não achava o `asterisk` por causa do
`PATH`; corrigido em `comum.sh`).

---

## 13. Atualização do MagnusBilling com conferência

### Situação atual: as atualizações oficiais estão PAUSADAS

O `aplicar.sh` **comenta** a linha da atualização automática oficial (`protected/commands/update.sh`,
01:30) com o prefixo `#COMUNIC-atualizacao-manual#`. No lugar dela fica a **conferência semanal**
(segundas 07:10 de Brasília), em modo `--verificar`: baixa o pacote oficial numa pasta separada,
confere a compatibilidade e **só manda e-mail** quando sai versão nova. **Nada é aplicado sozinho.**

Para o MagnusBilling ser atualizado, alguém precisa rodar `bash comunic/atualizar-mb8.sh`
(ou trocar o modo da conferência para `--auto`, que aplica sozinho **somente** pacotes 100% compatíveis).

### Como funciona

| Comando | O que faz |
|---|---|
| `bash comunic/atualizar-mb8.sh --verificar` | baixa `MagnusBilling8-current.tar.gz` para `/var/lib/mb8-comunic/novo/`, compara com o instalado, roda `compat.sh` e grava o relatório. **Não aplica** |
| `bash comunic/atualizar-mb8.sh` | confere, pergunta (`SIM`; no REVISAR pede `REVISADO`) e aplica |
| `bash comunic/atualizar-mb8.sh --auto` | aplica sozinho só se o veredito for COMPATÍVEL e nenhuma dependência mudou |
| `--pacote ARQ.tar.gz` | usa um pacote já baixado |
| `--ignorar-janela` | permite atualizar perto do dia da recarga |

Aplicar = backup completo (`/root/mb8-antes-atualizacao-DATA/`: banco, arquivos, crontab) → extrai
**o mesmo pacote conferido** → `updateCommand.sh` oficial (migração do banco) → `aplicar.sh` →
`saude.sh --completo`. Se a conferência final falhar, nada é desfeito sozinho: o relatório e o
e-mail trazem os comandos para voltar.

Bloqueios: janela da recarga (2 dias antes até 1 dia depois), veredito INCOMPATÍVEL, existência de
`protected/commands/update2.sh` (procedimento especial do fabricante).

O que o `compat.sh` confere num pacote novo:

1. o `BaseController` continua com o mecanismo de overrides;
2. `User` (`rules`, `beforeSave`) e `Configuration` (`checkConfg`) continuam com o que estendemos; sessão `isAdmin` existe;
3. o pacote não traz arquivo com o nome dos nossos;
4. a migração oficial do banco não usa nossos nomes (`plan_type`, `recurring_value`, `pkg_recurring_credit`, chaves de configuração, `planconsumption`);
5. `index.html` e traduções no formato onde fazemos o acréscimo; `app.js` com as classes usadas;
6. os arquivos oficiais de que dependemos (`BaseController`, `Controller`, `Model`, `AccessManager`, `User`, `Configuration`, `UserController`, `AuthenticationController`) são iguais aos da **base validada** (`/var/lib/mb8-comunic/base-validada.sha256`, gravada a cada `aplicar.sh` bem-sucedido).

### Como validar o estado das atualizações

```bash
# a automática oficial está desligada? (a linha deve começar com #COMUNIC-atualizacao-manual#)
crontab -l | grep -n "update.sh"
# modo da conferência semanal (--verificar = só avisa; --auto = aplica se 100% compatível)
crontab -l | grep comunic-verificar

# versão instalada (banco) e versão que o último pacote baixado leva
mariadb mbilling -N -e "SELECT config_value FROM pkg_configuration WHERE config_key='version';"
ls -t /var/lib/mb8-comunic/novo/relatorio-*.txt 2>/dev/null | head -1 | xargs -r cat

# último pacote visto e último aplicado (sha256)
cat /var/lib/mb8-comunic/ultimo-visto.sha256 /var/lib/mb8-comunic/ultimo-aplicado.sha256 2>/dev/null

# conferir agora se há versão nova (somente baixa e confere; não aplica)
bash $REPO/comunic/atualizar-mb8.sh --verificar
```

Leitura do relatório: "Nenhuma versão nova" = o instalado já é o pacote atual. Caso contrário, o
veredito diz se dá para aplicar.

### Ligar/desligar a atualização automática compatível

```bash
crontab -e     # na linha "# comunic-verificar", troque --verificar por --auto (ou o contrário)
```

O `aplicar.sh` mantém a escolha nas próximas execuções. **Não** descomente a linha `update.sh` oficial:
o `aplicar.sh` (e o vigia) volta a comentá-la e o `saude.sh` acusa `FALHA`.

---

## 14. Instalação, migração e importação

| Script | Uso | Altera? |
|---|---|---|
| `instalar.sh [--fuso America/Sao_Paulo]` | servidor novo: instalador oficial (30–60 min) + `aplicar.sh`. Não reinicia sozinho | sim (servidor vazio) |
| `aplicar.sh [--silencioso] [--forcar]` | 7 etapas: compatibilidade → backup → devolve oficiais da v11 → copia `MANIFEST` → traduções/index.html/regras do 55 → crontab + `PlanConsumptionSetup` → `saude.sh` e grava `custom/APLICADO.txt` | sim |
| `importar-banco.sh DUMP [--teste]` | banco **inteiro** de um MB7/MB8: backup, importa, `UpdateMysql` (MB7→MB8, sip→pjsip), `PlanConsumptionSetup`, gera PJSIP | sim (substitui o banco) |
| `migrar-dados.sh DUMP [opções]` | migração **seletiva** (clientes, SIP, DIDs, financeiro, tarifas, rotas dos provedores Comunic). Mantém planos já preenchidos. **Substitui** esses dados — não usar com o MB8 em produção | sim |
| `importar-novos.sh DUMP [--aplicar]` | depois da virada: traz do MB7 **só** clientes, contas SIP e DIDs que não existem no MB8. Sem `--aplicar` só mostra | só com `--aplicar` |
| `importar-planos.sh --modelo` / `CSV` / `CSV --aplicar` | preenche tipo de plano e valor recorrente a partir de planilha | só com `--aplicar` (com backup de `pkg_user`) |
| `gerar-pjsip.sh [--sem-reload]` | renomeia troncos com nome repetido (`NOME-ID`), gera `pjsip_magnus*.conf` (dono = usuário do Apache) e recarrega | sim |
| `conferir-producao.sh [--previa]` | checklist da recarga | não |

Validações depois de importar/migrar:

```bash
mariadb mbilling -N -e "SELECT config_value FROM pkg_configuration WHERE config_key='version';"  # versão MB8
asterisk -rx "pjsip show endpoints" | tail -3
asterisk -rx "pjsip show registrations"
ls -l /etc/asterisk/pjsip_magnus*.conf        # dono = usuário do Apache (www-data), grupo asterisk, 0660
bash $REPO/comunic/saude.sh --completo
```

Detalhes e opções: cabeçalho de cada script, [../README.md](../README.md) e
[ROTEIRO-MAGALU.md](ROTEIRO-MAGALU.md).

---

## 15. Rotina operacional

| Quando | O quê | Comando |
|---|---|---|
| Toda segunda 07:10 | conferência automática de versão nova (e-mail se houver) | automático |
| A cada 5 min | vigia | automático |
| Dia 19 (véspera) | conferir e gerar a prévia para o financeiro | `bash $REPO/comunic/conferir-producao.sh --previa` |
| Dia 20, 00:00 / 00:30 | backup e recarga (e-mails ao financeiro) | automático |
| Dia 20, manhã | conferir a rotina | consultas da seção 8 ("depois da rotina") |
| Novo commit no repositório | aplicar a customização | `cd $REPO && git pull && bash comunic/aplicar.sh` |
| E-mail de versão nova | avaliar e aplicar fora da janela da recarga | `bash $REPO/comunic/atualizar-mb8.sh` |
| Cliente novo criado no MB7 (transição) | trazer só o novo | `bash $REPO/comunic/importar-novos.sh DUMP` e depois `--aplicar` |

Processo do financeiro: **não fazer mais "Ajuste de Saldo" manual** nos clientes com plano — a rotina
faz. Ajuste manual no mês antes do dia 20 faz o cliente receber em dobro (o `conferir-producao.sh`
avisa).

---

## 16. Desfazer e recuperar

| Situação | Como desfazer |
|---|---|
| Recargas de um mês erradas | ver abaixo |
| Suspender a recarga | `crontab -e` e comentar as 2 linhas `RecurringCredit` |
| Recarga das 00:30 não deve rodar (backup estranho) | antes das 00:30, comentar a linha `RecurringCredit` sem `backup` |
| Arquivos substituídos pelo `aplicar.sh` | `/root/mb8-custom-backup-DATA/` (manuais) ou `-auto-` (vigia) — inclui `crontab-root.txt` e `tabelas.sql` |
| Atualização oficial com problema | `/root/mb8-antes-atualizacao-DATA/` (comandos abaixo) |
| Desligar vigia / conferência | comentar `# comunic-vigia` / `# comunic-verificar` no `crontab -e` |
| Sem PHP para rodar o setup | SQL manual: `comunic/sql/plan_consumption_manual.sql` |

Desfazer as recargas de um mês (**ALTERA saldos**; troque AAAAMM e faça backup antes):

```bash
mariadb-dump --single-transaction mbilling pkg_user pkg_refill pkg_recurring_credit | gzip > /root/antes-desfazer-RC-$(date +%Y%m%d-%H%M).sql.gz
mariadb mbilling -e "
UPDATE pkg_user u JOIN pkg_refill r ON r.id_user=u.id SET u.credit=u.credit-r.credit WHERE r.description LIKE '%[RC-AAAAMM]%';
DELETE FROM pkg_refill WHERE description LIKE '%[RC-AAAAMM]%';
DELETE FROM pkg_recurring_credit WHERE month='AAAAMM';"
# depois, se quiser refazer:  cd /var/www/html/mbilling && php cron.php RecurringCredit agora
```

Voltar uma atualização oficial (**ALTERA tudo**):

```bash
B=/root/mb8-antes-atualizacao-AAAAMMDD-HHMMSS
tar xzf $B/mbilling-arquivos.tar.gz -C /var/www/html
gunzip -c $B/mbilling.sql.gz | mariadb mbilling
crontab $B/crontab-root.txt
```

---

## 17. Referência: arquivos, logs e estado no servidor

| Caminho | Conteúdo |
|---|---|
| `/opt/mb8-comunic` | clone do repositório — **não apagar nem mover** (vigia e conferência rodam daqui) |
| `/var/www/html/mbilling/custom/APLICADO.txt` | commit aplicado, data, versão do banco, resultado da conferência |
| `/var/log/mb8-comunic.log` | log de `aplicar`, vigia, atualização e alertas |
| `/var/www/html/mbilling/protected/runtime/recurring_credit/` | CSVs de backup e Relatório de Recarga |
| `/var/www/html/mbilling/protected/runtime/*ecurring*.log` | log do comando `RecurringCredit` |
| `/var/lib/mb8-comunic/base-validada.sha256` / `.versao` | arquivos oficiais da última combinação que funcionou |
| `/var/lib/mb8-comunic/novo/` | último pacote oficial baixado, árvore extraída e relatórios da conferência |
| `/var/lib/mb8-comunic/ultimo-visto.sha256` / `ultimo-aplicado.sha256` | controle de versões vistas/aplicadas |
| `/var/lib/mb8-comunic/vigia.estado` | hora do último alerta urgente do vigia |
| `/root/mb8-custom-backup-*` | backups do `aplicar.sh` (10 manuais + 10 automáticos) |
| `/root/mb8-antes-atualizacao-*` | backup completo antes de cada atualização oficial (sem limpeza automática — acompanhar o disco) |
| `/etc/asterisk/extensions_magnus.conf` | regras do 55 no `[billing]` |

Linhas do crontab do root instaladas pela customização (horários convertidos para o fuso do servidor):

```text
0 0 * * * php /var/www/html/mbilling/cron.php RecurringCredit backup
30 0 * * * php /var/www/html/mbilling/cron.php RecurringCredit
*/5 * * * * flock -n /run/lock/mb8-comunic-vigia.lock bash /opt/mb8-comunic/comunic/vigia.sh # comunic-vigia
10 7 * * 1 bash /opt/mb8-comunic/comunic/atualizar-mb8.sh --verificar --silencioso # comunic-verificar
#COMUNIC-atualizacao-manual# <linha oficial do update.sh, desligada>
```
