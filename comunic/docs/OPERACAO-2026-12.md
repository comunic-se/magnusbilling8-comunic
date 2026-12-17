# Operação de dezembro de 2026 — firewall, sincronização MB7 → MB8 e rotinas

Registro de tudo o que foi feito no MB8 de produção entre 13 e 15/12/2026, antes da virada do
DNS em 19/12: o que mudou, por quê, onde está cada script e como conferir.

- Servidor MB8: Magalu, IP público `201.23.86.146`, interno `172.40.1.62/22`, Debian, fuso **UTC**
  (Brasília = UTC − 3h). Acesso: usuário `debian` e depois `sudo -i`.
- MB7 (antigo): Azure, `20.206.68.33`.
- MagnusBilling instalado: banco **8.0.0.25** (aplicado pelo `atualizar-mb8.sh` em 10/12/2026).
  Oficial mais novo no GitHub em 15/12: 8.0.0.27 (não aplicar antes de 20/12).
- Documentos relacionados: [GUIA-TECNICO.md](GUIA-TECNICO.md), [AUDITORIA-2026-11.md](AUDITORIA-2026-11.md),
  [PRODUCAO-recarga-recorrente.md](PRODUCAO-recarga-recorrente.md).

> Todos os comandos são para rodar **como root no MB8**, salvo quando indicado.

---

## Sumário

1. [Resumo das alterações](#1-resumo-das-alterações)
2. [Estado do servidor em 15/12](#2-estado-do-servidor-em-1512)
3. [Firewall](#3-firewall)
4. [Asterisk: portas, RTP e NAT](#4-asterisk-portas-rtp-e-nat)
5. [Sincronização MB7 → MB8](#5-sincronização-mb7--mb8)
6. [Rotinas do MagnusBilling (cron e fora do cron)](#6-rotinas-do-magnusbilling)
7. [Arquivamento de CDR](#7-arquivamento-de-cdr)
8. [Decisões registradas](#8-decisões-registradas)
9. [Pendências](#9-pendências)
10. [Reinstalação: o que o repositório ainda não refaz](#10-reinstalação-o-que-o-repositório-ainda-não-refaz)
11. [Arquivos](#11-arquivos)

---

## 1. Resumo das alterações

| Data | Alteração | Onde | Situação |
|---|---|---|---|
| 10/12 | MagnusBilling 8.0.0.16 → 8.0.0.25 | `comunic/atualizar-mb8.sh` | aplicado |
| 14/12 | Inventário MB7 × MB8 e etapa **cadastro** da sincronização | `/root/sincronizar-mb7-mb8.sh` (v4) | prévia OK; **aplicação não confirmada** (ver 5) |
| 14/12 | Automação da etapa **movimento** para a noite de 19/12 | `/root/auto-sync-mb8.sh` (MB8), `/root/enviar-dump-mb8.sh` (MB7), `/etc/cron.d` | agendado |
| 14/12 16:19 | Firewall próprio `firewall-comunic` (chain `COMUNIC-IN` + ipset, 237 IPs/redes) | `/usr/local/sbin/firewall-comunic.sh` + `firewall-comunic.service` | aplicado |
| 15/12 10:06 | Grupo de segurança Magalu `voip-operadoras` (12 regras) | painel Magalu | criado, **não ligado à VM** |
| 15/12 10:10 | Ping bloqueado (ICMP só tipos 3/11/12) | `firewall-comunic.sh` + `/etc/sysctl.d/90-sem-ping.conf` | aplicado |
| 15/12 10:13 | RTP só dos IPs liberados (`RTP_ORIGEM="lista"`) | `firewall-comunic.sh` | aplicado |
| 15/12 10:38 | Asterisk: `transport-tcp` 5060 e RTP 10000–65000 | `asterisk-portas-mb8.sh --aplicar` | aplicado |
| 15/12 10:51 | RTP **de volta para 10000–20000** (o firewalld só libera essa faixa) | `/etc/asterisk/rtp.conf` | aplicado |
| 15/12 | Levantamento e validação de todas as rotinas do MagnusBilling | `comunic/rotinas-cron-mb8.sh` (v3) | validado |

---

## 2. Estado do servidor em 15/12

Resultado do `bash comunic/rotinas-cron-mb8.sh --validar` (15/12 ~13:00):

- **Serviços** ativos e ligando no boot: mariadb, asterisk, apache2, cron, fail2ban, firewalld,
  ntpsec, firewall-comunic. Magnus Sentinel instalado (`magnus-sentinel-ingest` rodando e
  5 timers). `magnusbilling-dns-cache` não instalado (opcional).
- **Servidor**: relógio sincronizado, disco 51%, memória disponível 37%.
- **Painel**: HTTP 200; pastas de runtime graváveis pelo Apache; `addmyip`/`delmyip` instalados.
- **Chamadas**: Asterisk 20.9.2; dialplan `[billing]` chama o AGI `mbilling.php`; `res_agi`
  carregado (confirmado com `asterisk -rx "module show like res_agi"`); 22 AGIs sem erro de
  sintaxe; **118 contatos PJSIP Avail** (mesmo número de 14/12); 18 troncos Registered; CDRs
  chegando e resumos em dia.
- **Comandos**: 35 comandos PHP sem erro de sintaxe.
- **E-mail**: SMTP cadastrado; `ComunicAlert` enviando para `suporte@comunic.se`.
- **Customização**: `saude.sh --completo` sem falhas.
- **Cron**: todas as rotinas oficiais **ativas** (inclusive as que cobram e mandam e-mail).

As duas falhas que a v2 do script mostrou ("res_agi não carregado" e "migração pendente") eram
erros do próprio script (`grep -q` com `pipefail` e leitura da versão do código). Corrigido na v3.

---

## 3. Firewall

O MB8 tem **três camadas**, e um pacote precisa passar em todas:

1. **Grupo de segurança da Magalu** (fora da VM).
2. **firewalld** (nftables), que já vinha ativo no MB8. Libera `22/tcp 80/tcp 443/tcp 5060/udp 10000-20000/udp`.
   Os bans do fail2ban passam por ele.
3. **firewall-comunic** (iptables + ipset): chain `COMUNIC-IN` na posição 3 do `INPUT`, depois
   das chains do fail2ban.

### Política em produção

| Porta | Quem pode |
|---|---|
| 80, 443 TCP | qualquer origem (painel; o fail2ban protege o login) |
| 22 TCP | qualquer origem enquanto `ADMIN_IPS` estiver vazio (decisão de 14/12: não restringir por enquanto). `SSH_EXTRA` = MB7 `20.206.68.33` até 20/12 |
| 5060 UDP/TCP, 5061 TCP | só os 237 IPs/redes liberados (169 operadoras + 17 Comunic + 51 clientes) |
| 10000–65000 UDP (RTP) | só os IPs liberados (`RTP_ORIGEM="lista"`, 15/12 10:13) |
| ICMP | tipos 3, 11 e 12 aceitos; ping descartado de qualquer origem |
| resto | DROP com log limitado, prefixo `COMUNIC-DROP` |

Ficam de fato abertos para SIP/RTP: 5060/UDP e RTP 10000–20000. O firewalld bloqueia 5060/TCP
e RTP acima de 20000, e não há TLS (falta certificado).

Correções de IP feitas ao montar a lista: Datora é `187.60.60.0/24` (a regra 904 do Azure tinha
`187.60.0.0/24`, que não contém nenhum IP da Datora); os 6 IPs oficiais da TIP vieram por e-mail
em 14/12; 11 IPs sem endpoint no MB8 foram mantidos por decisão do Pedro. Contato `4.228.56.5` no
cadastro é provável erro de digitação de `4.228.56.50` (Yeastar Comunic): corrigir no cadastro.

### Operação

```bash
bash /usr/local/sbin/firewall-comunic.sh status
journalctl -k | grep COMUNIC-DROP | tail          # pacotes barrados
journalctl -k | grep COMUNIC-DROP | grep DPT=     # RTP barrado (ligação muda?)
firewall-cmd --list-all                           # o que o firewalld libera
# mudar IPs: editar /usr/local/sbin/firewall-comunic.sh e
systemctl restart firewall-comunic
# voltar o RTP para qualquer origem:
sed -i 's/^RTP_ORIGEM=.*/RTP_ORIGEM="any"/' /usr/local/sbin/firewall-comunic.sh && systemctl restart firewall-comunic
# desligar tudo:
systemctl stop firewall-comunic
```

IP novo (cliente ou operadora) = incluir **no firewall-comunic** e, se o grupo da Magalu passar
a filtrar por IP, também lá.

### Grupo de segurança Magalu `voip-operadoras`

ID `095ef504-692b-4b60-b2b2-6d740c1b3ce3`. 12 regras, todas para qualquer IP: saída tudo;
entrada 80 e 443 TCP, 5060 UDP, 5060–5061 TCP, 10000–65000 UDP (IPv4 e IPv6). Sem ICMP de
entrada (decisão de 15/12) e **sem 22/TCP**: só ligar ao MB8 **junto** com o grupo atual (os
grupos somam regras) ou depois de criar a regra da 22. O filtro por IP fica só no
firewall-comunic. A cota de regras é da conta na zona: a primeira tentativa de filtrar por IP
no grupo bateu nela (15/12 09:10).

### fail2ban

8 jails ativas (ast-cli-attck, ast-hgc-200, asterisk-iptables, asterisk-manager, ip-blacklist,
mbilling_ddos, mbilling_login, sshd). O `ignoreip` só tem `127.0.0.1` e `201.23.86.146`, e
ast-cli-attck/asterisk-manager banem **para sempre** na primeira falha: risco de banir uma
operadora. A correção `/etc/fail2ban/jail.d/zz-comunic.local` (ignoreip com localhost, MB8,
172.40.0.0/22, Comunic e operadoras; 181 entradas) foi preparada e **não instalada**.

### NAT

`/etc/asterisk/pjsip.conf`: `external_media_address` e `external_signaling_address` =
`201.23.86.146`, `local_net = 172.40.0.0/22`. A Yeastar Comunic (Azure) anuncia o IP privado
`10.1.0.5` no SDP: só tem áudio com `rtp_symmetric=yes`, `force_rport` e `rewrite_contact` no
endpoint dela; o certo é corrigir o NAT na Yeastar.

---

## 4. Asterisk: portas, RTP e NAT

`asterisk-portas-mb8.sh` (backup em `/root/asterisk-antes-portas-*.tgz`, não reinicia o Asterisk):

```bash
bash asterisk-portas-mb8.sh            # mostra o que vai mudar
bash asterisk-portas-mb8.sh --aplicar  # aplica; depois: systemctl restart asterisk (derruba chamadas)
```

Estado final em produção (15/12 10:51): `transport-udp` e `transport-tcp` em `0.0.0.0:5060`,
**RTP 10000–20000** (`rtpend=20000`, igual ao firewalld). O `transport-tcp` existe mas não tem
efeito enquanto o firewalld bloquear 5060/TCP. TLS 5061 só com `CERT`/`KEY` preenchidos.

**Atenção:** a cópia do script no repositório ainda tem `RTP_FIM=65000`. Rodar de novo sem
ajustar volta o RTP para 65000 e quebra o áudio acima de 20000.

---

## 5. Sincronização MB7 → MB8

### Objetivo e regra

O MB8 tem que ter tudo o que está no MB7, mantendo o que só existe no MB8. **Não** importar o
dump inteiro do MB7 por cima (apagaria tipo de plano, valor recorrente, `pkg_recurring_credit`
e as marcas `[RC-AAAAMM]`). A importação completa pelo procedimento oficial foi considerada de
novo em 15/12 e **cancelada**.

- O MB7 vence no que diverge: clientes, SIP, DIDs e destinos, troncos, grupos, fornecedores,
  prefixos, tarifas, recargas e CDRs.
- Fica do MB8: colunas exclusivas (`plan_type`, `recurring_value`...), `pkg_recurring_credit`,
  recargas `[RC-...]`, `pkg_configuration`, SMTP, servidores, módulos, métodos de pagamento,
  `providertech` pjsip e os troncos `DATORA-IN*`.
- Saldo = saldo do MB7 − consumo feito no MB8.

### `sincronizar-mb7-mb8.sh` (v4)

```bash
bash sincronizar-mb7-mb8.sh                                  # PRÉVIA na cópia mbilling_teste
bash sincronizar-mb7-mb8.sh --etapa cadastro --aplicar       # tudo menos saldo; gera o PJSIP
bash sincronizar-mb7-mb8.sh --etapa movimento --aplicar --dump /root/mb7-XXXX.sql.gz
```

- `--aplicar` faz backup `/root/mb8-antes-sync-*.sql.gz` antes de gravar.
- Movimento: recargas do MB7 (casadas por id + cliente + valor + descrição), CDRs (triggers
  desligados só durante a cópia e recriados; lock do resumo), saldo final, resumos do MB7 e o
  ponteiro `pkg_cdr_summary_ids`. Para se houver cliente do MB7 sem correspondente no MB8.
- O MB8 tem o trigger `update_user_credit_after_insert` em `pkg_cdr` (desconta o sessionbill a
  cada CDR inserido); por isso o trigger é desligado durante a cópia.
- Prévia de 14/12: ~3,5 min; saldo 19.116,66 = MB7 19.158,68 − 42,02 consumidos no MB8.

**Etapa cadastro: a conferir.** A conferência de tarifas de 15/12 (`comunic/servidor/conferir-tarifas-mb7-mb8.sh`) indica que ela **não foi aplicada** no `mbilling`: faltam 255.440 tarifas dos 5 planos DAT e 56.707 prefixos; as tarifas dos planos NVO e GTG apontam para outro grupo de tronco; o fornecedor BRDID não tem tarifas de custo; parazao, proelis, triglav e trincabelfortroxo continuam no plano do MB8. Precisa ser aplicada **antes de 19/12**, porque a etapa movimento usa os mapas de prefixo e plano. Quando aplicada, a consequência é: o status segue o MB7 (bahiaweb, hinfros,
infominas, 90705187000111 e DIDs do parazao ficaram inativos; agrtelecom, demo, elife-trial,
linche, waltele e 11117832000109 voltaram a ativos). 13 troncos novos entraram no PJSIP.

### Automação da noite de 19/12

1. **MB7** — `enviar-dump-mb8.sh` (root): salva `/root/ainda-no-mb7-*.txt`, para o Asterisk,
   faz o `mysqldump` (credenciais de `res_config_mysql.conf`), confere e manda por `scp` com a
   chave `/root/.ssh/mb8_sync` para `debian@201.23.86.146:~/mb7-sync/` (`.sql.gz` + `.md5` + `.ok`).
   Agendado em `/etc/cron.d`: `0 22 19 12 *` se o MB7 estiver em −03, `0 1 20 12 *` se em UTC.
2. **MB8** — `auto-sync-mb8.sh` (root), `/etc/cron.d`: `5 1 20 12 * root bash /root/auto-sync-mb8.sh`
   (22:05 de Brasília). Espera o `.ok` por até 70 min, confere o md5 e roda
   `--etapa movimento --aplicar --dump`.
   - Sucesso → `/root/AUTO-SYNC-OK-*.txt`.
   - Falha → `/root/AUTO-SYNC-FALHOU-*.txt` e **segura a recarga**: `recurring_credit_day` 20 → 21.
3. `--teste` nos dois: não para o Asterisk, só faz prévia e não mexe na recarga.

### Roteiro

- **19/12**: avisar o financeiro (não lançar recarga manual no MB7 no dia 20); virar o DNS
  `sbc.comunic.se` para `201.23.86.146` antes das 22:00 (Cloudflare, manual). O resto é automático.
- **20/12 de manhã**: conferir `/root/AUTO-SYNC-OK-*` ou `FALHOU` e o relatório de recarga;
  apagar os arquivos de `/etc/cron.d` da sincronização.
- **Depois**: apagar `mbilling_mb7novos`, `mbilling_teste`, `mb7sync` e os dumps (LGPD); tirar a
  chave `mb8_sync` do `authorized_keys`; tirar o MB7 de `SSH_EXTRA` no firewall.

---

## 6. Rotinas do MagnusBilling

Fonte: `magnussolution/magnusbilling`, commit `806ae78` (13/12/2026). O bloco de crontab do
`script/install.sh` é igual no oficial e neste repositório.

### No cron (oficial)

| Rotina | Onde | Quando (UTC) | O que faz | Grupo |
|---|---|---|---|---|
| SummaryTablesCdr | root | `*/2` | resumos de CDR do painel | segura |
| statussystem | root | cada min | status do sistema | segura |
| callchart | root | cada min | chamadas online (laço até o minuto 59) | segura |
| TrunkSIPCodes | root | cada min | códigos SIP dos troncos | segura |
| didwww | root | cada min | ativa DIDs da DIDWW | segura |
| Backup | root | 02:00 | dump + `/etc/asterisk` em `/usr/local/src/magnus/backup` | segura |
| clear_memory | root | 04:00 | limpa cache se uso > 50% | segura |
| SipTrace | /etc/crontab | `*/2` | captura do menu SIP Trace | segura |
| cryptocurrency | /etc/crontab | cada min | pagamentos em cripto | segura |
| failtwobanip | /etc/crontab | `*/2` | menu Firewall ↔ fail2ban; reescreve o `ignoreip` | envia |
| alarm | root | `*/5` | alarmes por e-mail | envia |
| NotifyClient | root | :01 | e-mail de saldo baixo a clientes | envia |
| NotifyClientDaily | root | 23:59 | e-mail diário de saldo a clientes | envia |
| massivecall | root | cada min | disca campanhas de voz | envia |
| PhoneBooksReprocess | root | `*/3` | reprocessa agendas | envia |
| WhatsappCampaign | root | cada min | campanhas de WhatsApp | envia |
| DidCheck | root | 22:01 | cobra DID e **libera o DID** de quem não tem saldo | cobra |
| PlanCheck | root | 23:01 | cobra Ofertas | cobra |
| servicescheck | root | 08:08 | cobra Serviços | cobra |
| update.sh | root | 01:30 | atualização automática oficial | **desligada** pela Comunic |

Pontos de atenção do código oficial:

- **failtwobanip**: só roda com admin logado recentemente; troca a linha `ignoreip` do
  `jail.local` por 127.0.0.1 + servidores + contas SIP de IP fixo + itens IgnoreIP do menu.
  Os IPs dos **troncos não entram** (o laço usa a lista errada). Instalar o `zz-comunic.local`.
- **Backup**: sem rotação; `mysqldump` sem `--single-transaction` trava as tabelas durante o
  dump (23:00 de Brasília).
- O `importar-banco.sh --teste` comenta com `#TESTE#` todas as rotinas menos RecurringCredit e
  SummaryTablesCdr.

### Fora do cron

Nenhuma é chamada pelo painel.

| Rotina | Situação no MB8 (15/12) |
|---|---|
| CallArchive | manual; ver seção 7 |
| DeleteCall | manual; apaga CDR de 0 s com mais de 15 dias (9 hoje) |
| UserDiskSpace | só com limite de gravação por cliente; nenhum cliente usa |
| ConvertAudiotoGSM | nenhum áudio a converter |
| **EFI** | meio de pagamento **ativo**. A Efí confirma pelo webhook do painel (`EfiController`); o comando é a varredura de reserva, sem cron oficial |
| PlaceToPay | não usado |
| Start0800CallBack | nenhum callback pendente |
| Sms | nenhuma campanha de SMS |
| SipProxyAccounts, ImportCdrCSV_C | servidor único, não se aplicam |
| Firewalld (comando) | tabela `pkg_ip_list_entries` não existe; legado |
| SsmtpConfig | só ssmtp/CentOS |
| Portabilidade | consulta manual |
| UpdateMysql | só dentro do `atualizar-mb8.sh` |
| `clear_logs.sh` | **nunca agendar**: apaga o log que o fail2ban lê |
| Serviços/timers | Magnus Sentinel (ingest + 5 timers), `magnusbilling-dns-cache` (não instalado) |

### `comunic/rotinas-cron-mb8.sh` (v3)

```bash
bash comunic/rotinas-cron-mb8.sh --validar            # confere tudo, só leitura
bash comunic/rotinas-cron-mb8.sh --listar             # situação de cada rotina no cron
bash comunic/rotinas-cron-mb8.sh --previa             # o que cada rotina faria hoje (só leitura)
bash comunic/rotinas-cron-mb8.sh --testar seguras     # roda cada rotina segura 1 vez
bash comunic/rotinas-cron-mb8.sh --habilitar NOME...  # liga no cron (backup antes)
bash comunic/rotinas-cron-mb8.sh --testar-email --confirmo
```

Rotinas dos grupos `envia` e `cobra` exigem `--confirmo`. `update.sh` nunca é ligada. Backups do
cron em `/root/crontab-root-antes-rotinas-*.txt` e `/root/etc-crontab-antes-rotinas-*.txt`.

---

## 7. Arquivamento de CDR

`php cron.php CallArchive` não está no cron oficial. Move de `pkg_cdr` para `pkg_cdr_archive` (e
de `pkg_cdr_failed` para `pkg_cdr_failed_archive`) o que for mais antigo que
`archive_call_prior_x_month` (6 meses no MB8), em lotes de 10 mil com 60 s de pausa; depois apaga
do arquivo o que passar de `delete_cdr_archived_prior_x_month` (0 = nunca).

Problemas do código oficial: o `INSERT` ignora erro e o `DELETE` roda mesmo assim (pode perder
CDR); copia só 15 colunas e o `id` muda; o `pkg_cdr_failed` vai num lote único; sobra um resto
de menos de 10 mil linhas. **Não rodar antes de 20/12.** Hoje nada seria arquivado.

---

## 8. Decisões registradas

| Data | Decisão |
|---|---|
| 14/12 11:10 | No que diverge vale o MB7; o MB8 mantém o que é exclusivo dele; saldo = MB7 − consumo no MB8 |
| 14/12 11:38 | Cadastro do MB7 congelado (não haverá mais alterações lá) |
| 14/12 12:44 | Movimento de 19/12 automático por cron |
| 14/12 | Recarga de 20/12 pela rotina do MB8 (00:00 backup, 00:30 recarga, Brasília) |
| 14/12 | Não restringir o SSH por enquanto (`ADMIN_IPS` vazio) |
| 14/12 | Manter os 11 IPs sem endpoint no MB8, com as regras da TIP/Datora |
| 15/12 | Grupo Magalu: sem ICMP de entrada; filtro por IP só no MB8 |
| 15/12 10:13 | RTP só dos IPs liberados |
| 15/12 10:48 | Encerradas as alterações de firewall |
| 15/12 | Importação completa do MB7 pelo procedimento oficial: **cancelada** |
| 15/12 | Não reinstalar o Debian antes da virada |
| 19/11 | Franquia com valor recorrente 0 = cobrança por consumo (não recarrega, está certo) |

---

## 9. Pendências

### Antes de 19/12

- [ ] **Confirmar e aplicar a etapa cadastro** (`--etapa cadastro`, depois `--aplicar`) e rodar `conferir-tarifas-mb7-mb8.sh` de novo.
- [ ] 10 clientes ativos em planos sem nenhuma tarifa no MB8 (conferência de 15/12).
- [ ] **35 clientes ativos sem tipo de plano ou com recorrente 0** (`conferir-producao.sh`).
      Separar os que são Franquia com valor 0 (cobrança por consumo, correto) dos que estão
      realmente sem plano; acertar estes com o financeiro.
- [ ] `rotinas-cron-mb8.sh --previa`: ver o que DidCheck, PlanCheck e servicescheck cobram e
      decidir se continuam ligadas.
- [ ] `rotinas-cron-mb8.sh --testar-email --confirmo`.
- [ ] EFI: conferir recargas paradas em "Aguardando" e se o webhook da Efí aponta para o MB8.
- [ ] Instalar `/etc/fail2ban/jail.d/zz-comunic.local` (evita banir operadora para sempre).
- [ ] Trocar `finance_email` (ainda `pedro.lucena@comunic.se`) pelo e-mail do financeiro.
- [ ] Alerta por e-mail se o `auto-sync-mb8.sh` falhar.
- [ ] Confirmar que o `RecurringCredit` respeita `recurring_credit_day`.

### 20/12

- [ ] Conferir `/root/AUTO-SYNC-OK-*`, o relatório de recarga e os e-mails do financeiro.
- [ ] Uma ligação de teste por operadora; `journalctl -k | grep COMUNIC-DROP`.
- [ ] Apagar os arquivos de `/etc/cron.d` da sincronização.

### Depois

- [ ] Limpeza LGPD: `mbilling_mb7novos`, `mbilling_teste`, `mbilling_origem`, dumps em `/root`
      e no MB7; chave `mb8_sync`; MB7 fora do `SSH_EXTRA`.
- [ ] Revisar e aplicar a versão oficial 8.0.0.26/27 (o vigia avisou em 14/12 que arquivos de
      que dependemos mudaram).
- [ ] Levar firewall, Asterisk e fail2ban para o `aplicar.sh` (seção 10).
- [ ] Certificado para TLS 5061; corrigir NAT da Yeastar e o contato `4.228.56.5`.
- [ ] `ADMIN_IPS` quando decidir restringir o SSH.
- [ ] Ligar o grupo `voip-operadoras` à VM (com a regra da 22 ou junto do grupo atual).
- [ ] Pendências da auditoria de novembro (P1–P12), em especial P1 (disco) e P2 (pacote validado).

---

## 10. Reinstalação: o que o repositório ainda não refaz

`comunic/instalar.sh` + `comunic/importar-banco.sh` reconstroem o MagnusBilling, a customização
e o banco. **Não** reconstroem, porque foi feito à mão no servidor:

- firewall-comunic (script, serviço e lista de IPs), regras do firewalld, sysctl sem ping;
- `rtp.conf`, `transport-tcp` e as linhas de NAT do `pjsip.conf`;
- `zz-comunic.local` do fail2ban;
- scripts e agendamentos da sincronização (`/root`, `/etc/cron.d`, chave SSH);
- arquivos fora do banco: `protected/runtime/recurring_credit/`, gravações em
  `/var/spool/asterisk/monitor`;
- a versão: o instalador baixa o pacote oficial mais novo, não o validado.

Recomendação: depois de 20/12, levar os três primeiros itens para o `aplicar.sh`, criar um
backup completo e ensaiar a reinstalação numa VM nova com `importar-banco.sh --teste`.

---

## 11. Arquivos

### Neste repositório

| Arquivo | O que é |
|---|---|
| `comunic/rotinas-cron-mb8.sh` | levantamento, validação, prévia, teste e ativação das rotinas (v3) |
| `comunic/servidor/firewall-comunic.sh` | firewall do MB8 — **cópia de 14/12**, ver abaixo |
| `comunic/servidor/asterisk-portas-mb8.sh` | portas do Asterisk — **cópia de 14/12** (`RTP_FIM=65000`) |
| `comunic/servidor/sincronizar-mb7-mb8.sh` | sincronização MB7 → MB8 (cópia antiga, sem `--etapa`; trazer a v4 do servidor) |
| `comunic/servidor/conferir-tarifas-mb7-mb8.sh` | compara tarifas, prefixos e planos do MB7 (dump) com o MB8; só leitura |

A cópia do firewall no repositório difere da produção em três pontos: `RTP_ORIGEM="any"`
(produção: `"lista"`), as duas regras de `echo-request` (removidas na produção) e
`SSH_EXTRA` com o MB7 (tirar depois de 20/12). Antes de usar a cópia do repositório num
servidor, atualize-a a partir de `/usr/local/sbin/firewall-comunic.sh`.

### Só nos servidores (trazer para `comunic/servidor/` antes do commit)

| Servidor | Arquivo |
|---|---|
| MB8 | `/usr/local/sbin/firewall-comunic.sh` (versão em produção) |
| MB8 | `/root/sincronizar-mb7-mb8.sh` (conferir se é a v4) |
| MB8 | `/root/auto-sync-mb8.sh` |
| MB8 | `/root/inventario-mb7-mb8.sh`, `/root/detalhe-mb7-mb8.sh`, `/root/conflitos-mb7-mb8.sh` |
| MB8 | `/etc/fail2ban/jail.d/zz-comunic.local` (se instalado) e `/etc/sysctl.d/90-sem-ping.conf` |
| MB7 | `/root/enviar-dump-mb8.sh` |
| PC | `sg-voip-operadoras.ps1`, `sg-ajuste.ps1` (grupo Magalu; histórico) |

**Nunca** pôr no repositório: dumps (`*.sql.gz`, `backups-mb7/`), chaves SSH, a senha do banco
ou do SMTP. Os dumps já estão no `.gitignore`/`.git/info/exclude`.
