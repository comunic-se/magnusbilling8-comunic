# MagnusBilling 8 — Comunic

Código-fonte do **MagnusBilling 8** com as **customizações da Comunic**: tipo de plano,
valor recorrente, Relatório de Recarga (Consumo por Plano), recarga mensal automática,
proteções contra a atualização oficial e os scripts de instalação, migração e importação
do MB7.

> [!NOTE]
> Esta documentação trata **somente do que a Comunic alterou e acrescentou**.
> Para a documentação oficial do MagnusBilling (instalação, módulos, wiki, API, suporte),
> use o repositório oficial: **<https://github.com/magnussolution/magnusbilling>**.

**Base oficial:** MagnusBilling 8.0.0.16 · **Versão Comunic:** 1.3 + ajustes de nov/2026 (ver [CHANGELOG](CHANGELOG.md))

---

## Sumário

- [O que foi customizado](#o-que-foi-customizado)
- [Como a customização é aplicada](#como-a-customização-é-aplicada)
- [Início rápido](#início-rápido)
- [Scripts da Comunic](#scripts-da-comunic)
- [Proteções contra a atualização oficial](#proteções-contra-a-atualização-oficial)
- [Documentação detalhada](#documentação-detalhada)
- [Licença e créditos](#licença-e-créditos)

---

## O que foi customizado

| Funcionalidade | Onde aparece no painel |
|---|---|
| **Tipo de plano** (Plano de Minutos, de Franquia, Ilimitado) e **Valor recorrente** no cadastro do usuário. Cliente e revenda não veem nem alteram esses campos | Clientes > Usuários > aba Geral |
| **Relatório de Recarga / Consumo por Plano**: cliente, tipo de plano, valor recorrente, saldo na recarga, recarga, valor a pagar, situação, totais e exportação CSV | Relatórios > Consumo por Plano (grupos de administrador) |
| **Recarga mensal automática** (`RecurringCredit`): backup às 00:00 e recarga às 00:30 (Brasília) no dia configurado, com a marca `[RC-AAAAMM]` e e-mails ao financeiro. `RecurringCredit agora` faz a recarga na hora (teste ou recarga manual) | Faturamento > Recargas; e-mails |
| **Configurações novas**: `finance_email`, `recurring_credit_groups` (padrão 3), `recurring_credit_day` (padrão 20), `comunic_alert_email` | Configurações > Configuração |
| **Regras do 55 no dialplan** (`_ZZXXXXXXXX` e `_0ZZXXXXXXXX` no `[billing]`): conferidas e recolocadas automaticamente se uma atualização apagar | `extensions_magnus.conf` |
| Traduções pt_BR das telas novas | `resources/locale` |

Regras de cálculo da recarga: [comunic/docs/PRODUCAO-recarga-recorrente.md](comunic/docs/PRODUCAO-recarga-recorrente.md).

## Como a customização é aplicada

**Nenhum arquivo oficial do MagnusBilling é alterado.** Tudo o que é da Comunic fica em
arquivos que não existem no pacote oficial, então a atualização oficial não os sobrescreve.
As mudanças no cadastro de usuário e nas configurações entram pelo mecanismo **oficial** de
overrides (`protected/config/overrides.php`).

| Arquivo | Função |
|---|---|
| `protected/config/overrides.php` | liga os overrides dos módulos `user` e `configuration` |
| `protected/models/overrides/UserOR.php` | campos `plan_type` e `recurring_value` no cadastro do usuário |
| `protected/models/overrides/ConfigurationOR.php` | validação das configurações novas |
| `protected/models/PlanConsumption.php` | regra do relatório |
| `protected/controllers/PlanConsumptionController.php` | tela e exportação CSV |
| `protected/components/FinanceReportMailer.php` | e-mails com anexos (financeiro e alertas) |
| `protected/commands/RecurringCreditCommand.php` | rotina `backup` / recarga / `agora` / `dryrun` |
| `protected/commands/PlanConsumptionSetupCommand.php` | cria colunas, tabela `pkg_recurring_credit`, menu, configurações e cron (idempotente) |
| `protected/commands/ComunicAlertCommand.php` | alertas técnicos por e-mail |
| `custom/mb8-custom.js` | telas novas (carregado depois do `app.js`; não recompila o Sencha) |
| `comunic/` | instalação, migração, importação, vigia, atualização com conferência e testes |

Lista exata do que vai para o servidor: [`comunic/MANIFEST`](comunic/MANIFEST).

Só 3 arquivos oficiais recebem um **acréscimo** (sem trocar nada): o `index.html` (uma linha
`<script>` para o `custom/mb8-custom.js`) e as duas traduções pt_BR. O **vigia** refaz esses
acréscimos sozinho se uma atualização oficial apagar.

## Início rápido

Servidor novo (Debian 11, 12 ou 13 mínimo), como root:

```bash
apt update && apt install -y git
git clone git@github.com:comunic-se/magnusbilling8-comunic.git /opt/mb8-comunic
cd /opt/mb8-comunic
bash comunic/instalar.sh --fuso America/Sao_Paulo   # mesmo fuso da produção atual
reboot
```

O servidor clona com uma **deploy key** somente leitura (como criar: [comunic/README.md](comunic/README.md#1-servidor-novo-instalação-limpa)).
O `instalar.sh` roda o instalador oficial (30 a 60 min) e depois aplica as customizações.
O painel abre com `root` / `magnus` e banco vazio — **troque a senha na hora**.

> Não apague nem mova `/opt/mb8-comunic`: o vigia e a conferência semanal rodam de lá.

Atualizar só a customização (novo commit neste repositório):

```bash
cd /opt/mb8-comunic && git pull && bash comunic/aplicar.sh
```

Passo a passo completo (importar banco, colocar a recarga em operação, atualizar o
MagnusBilling, desfazer): **[comunic/README.md](comunic/README.md)**.

## Scripts da Comunic

Todos em `comunic/`, rodados como root a partir de `/opt/mb8-comunic`.

| Script | Para que serve |
|---|---|
| `instalar.sh` | servidor novo: instalador oficial + customizações |
| `aplicar.sh` | copia os arquivos do `MANIFEST`, faz os acréscimos, instala cron/vigia (backup em `/root/mb8-custom-backup-DATA/`) |
| `importar-banco.sh DUMP [--teste]` | importa o banco **inteiro** de um MB7/MB8 e converte para o MB8 |
| `migrar-dados.sh` | migração **seletiva** do MB7 (clientes, SIP, DIDs, financeiro, tarifas e rotas Voxbeam/Algar/Datora/TIP/NVoip/Directcall). **Substitui** os dados — não usar com o MB8 já em produção |
| `importar-novos.sh DUMP [--aplicar]` | traz do MB7 **só** clientes, contas SIP e DIDs criados depois da migração, sem mexer no que já existe no MB8 (opções `--desde`, `--excluir`, `--grupo "NOME=ID"`, `--zerar-saldo-novos`, `--sem-recargas`) |
| `importar-planos.sh` | gera/importa o CSV de tipo de plano e valor recorrente dos clientes |
| `gerar-pjsip.sh` | corrige troncos com nome repetido e gera a configuração PJSIP |
| `conferir-producao.sh [--previa]` | checklist somente leitura antes do dia da recarga |
| `saude.sh [--completo]` | confere se a customização está inteira no servidor |
| `vigia.sh` | cron a cada 5 min: chama o `saude.sh`, reaplica e alerta por e-mail |
| `compat.sh` | confere se um pacote oficial novo é compatível com a customização |
| `atualizar-mb8.sh` | atualização oficial com conferência (`--verificar`, interativo ou `--auto`) |
| `testes/` | cenários automáticos da recarga — **somente em VM**, alteram clientes e saldos |

## Proteções contra a atualização oficial

| Proteção | Como funciona |
|---|---|
| Atualização automática oficial (01:30) **desligada** | o `aplicar.sh` comenta a linha `update.sh` no crontab |
| **Vigia** a cada 5 min | refaz `index.html`, traduções, arquivos e regras do 55 se sumirem; manda e-mail |
| **Conferência semanal** (segundas 07:10) | `atualizar-mb8.sh --verificar` baixa o pacote novo, roda o `compat.sh` e avisa. Não aplica |
| **Atualização com conferência** | só aplica o pacote conferido; backup antes, teste completo depois |
| Janela da recarga | não atualiza de 2 dias antes até 1 dia depois do dia da recarga |

Veredito do `compat.sh`: **COMPATÍVEL** (pode aplicar), **REVISAR** (dependências mudaram)
ou **INCOMPATÍVEL** (não aplicar). Alertas vão para o "E-mail de alertas técnicos"; log em
`/var/log/mb8-comunic.log`.

## Documentação detalhada

| Documento | Conteúdo |
|---|---|
| [comunic/README.md](comunic/README.md) | guia completo: instalação, importação, recarga, atualização, testes, desfazer |
| [comunic/docs/GUIA-TECNICO.md](comunic/docs/GUIA-TECNICO.md) | **guia técnico**: como foi pensado, como funciona e como validar cada parte pela linha de comando |
| [comunic/docs/PRODUCAO-recarga-recorrente.md](comunic/docs/PRODUCAO-recarga-recorrente.md) | checklist e regras da recarga recorrente; o que o financeiro valida; como desfazer |
| [comunic/docs/ROTEIRO-MAGALU.md](comunic/docs/ROTEIRO-MAGALU.md) | roteiro da migração MB7 → MB8 na Magalu |
| [comunic/docs/VM-HyperV-teste.md](comunic/docs/VM-HyperV-teste.md) | VM de teste no Hyper-V com Mailpit |
| [comunic/docs/AUDITORIA-2026-11.md](comunic/docs/AUDITORIA-2026-11.md) | auditoria de novembro de 2026: validações, correções e pendências |
| [CHANGELOG.md](CHANGELOG.md) | histórico das versões Comunic |

**Documentação oficial do MagnusBilling:** <https://github.com/magnussolution/magnusbilling>
(as pastas `wiki/` e `ia-docs/` deste repositório são a documentação oficial (traduzida para o português) que vem
com o código-fonte e não descrevem as customizações).

## Licença e créditos

MagnusBilling é criado e mantido por [Adilson Magnus / MagnusSolution](https://github.com/magnussolution)
e distribuído sob a [GNU LGPL v3.0](LICENSE). As customizações deste repositório seguem a mesma licença.
