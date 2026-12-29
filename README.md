# Git AI Assist

> Assistente Git para o terminal que usa IA para gerar commits, relatórios, descrições de PR, revisões e respostas curtas sobre comandos Git.

O **Git AI Assist** analisa o contexto do repositório — principalmente `git status` e diffs — e conversa com o provedor de IA configurado por você. Ele não hospeda nenhum modelo: você usa sua própria chave de API ou um modelo local com Ollama.

## Recursos

- **Múltiplos provedores**: Groq, OpenAI, xAI Grok, DeepSeek, OpenRouter, Ollama, Anthropic e provedor customizado.
- **`ask`**: resposta curta para dúvidas como “como resetar o último commit?”. Perguntas comuns — resetar/desfazer commits, ver histórico e descartar alterações não commitadas — são respondidas por uma base local, **sem IA e sem gastar tokens**. Se a resposta trouxer comandos, eles só são executados depois da sua confirmação.
- **`chat`**: conversa interativa no terminal, com contexto recente da sessão.
- **`gen-commit`**: mensagem de commit no padrão Conventional Commits.
- **`gen-report`**: relatório diário de trabalho em português.
- **`gen-pr`, `review`, `explain` e `changelog`**: descrição de PR, revisão de código, explicação de commits e changelog em Markdown.
- **`doctor`**: verifica dependências, configuração, repositório e conectividade com a API.
- **Economia de tokens**: `ask`, `chat` e `review` podem usar um modelo rápido opcional; respostas do `ask` são propositalmente curtas.

---

## Requisitos

- Linux ou outro ambiente com Bash 4+.
- `git`, `curl` e `jq` instalados.
- Uma chave de API de um provedor suportado **ou** o Ollama rodando localmente.

---

## Instalação

### Via curl — versão fixa da release (recomendado)

```bash
curl -fsSL https://raw.githubusercontent.com/leandroleonard/git-ai-assist/v2.0.0/install.sh | bash
```

O instalador baixa o `git-ai-assist.sh` da tag `v2.0.0`, instala em `~/.local/bin/git-ai-assist`, ajusta o `PATH` se necessário e verifica a instalação. Para atualizar depois, basta rodar o comando da nova tag quando ela for publicada.

### Manual

Baixe `git-ai-assist.sh`, torne-o executável e coloque-o em um diretório do `PATH`:

```bash
chmod +x git-ai-assist.sh
sudo mv git-ai-assist.sh /usr/local/bin/git-ai-assist
```

### Clonando o repositório

```bash
git clone https://github.com/leandroleonard/git-ai-assist.git
cd git-ai-assist
chmod +x git-ai-assist.sh
sudo ln -s "$(pwd)/git-ai-assist.sh" /usr/local/bin/git-ai-assist
```

---

## Configuração inicial

Configure o provedor com:

```bash
git-ai-assist config
```

Liste os provedores disponíveis:

```bash
git-ai-assist providers
```

Teste dependências, configuração e conectividade:

```bash
git-ai-assist doctor
```

Por dentro, o assistente mantém duas configurações:

| Arquivo | Para que serve |
|---|---|
| `~/.config/git-ai-assist/config.env` | Provedor, URL, modelo, chave, autenticação e parâmetros globais. |
| `~/.config/git-ai-assist/history.log` | Histórico dos comandos executados pela ferramenta. |
| `<projeto>/.git-ai-assist/config.env` | Configuração opcional do projeto: branch padrão, auto-commit e modelo específico. |

Na primeira execução, se não houver configuração global, o assistente abre o setup interativo. O comando `init` configura apenas o projeto atual:

```bash
cd /seu/projeto
git-ai-assist init
```

### Ajustes rápidos sem abrir o setup

```bash
# Ver a configuração atual (a chave aparece mascarada)
git-ai-assist config show

# Alterar uma ou mais chaves específicas
git-ai-assist config set LLM_MODEL=gpt-4o-mini
git-ai-assist config set LLM_FAST_MODEL=llama-3.1-8b-instant
```

Chaves aceitas em `config set`: `LLM_TYPE`, `LLM_API_URL`, `LLM_MODEL`, `LLM_API_KEY`, `LLM_AUTH_TYPE`, `LLM_COMPAT`, `LLM_TEMPERATURE`, `LLM_MAX_TOKENS` e `LLM_FAST_MODEL`.

---

## Provedores suportados

| Provedor | Modelo padrão | Autenticação |
|---|---|---|
| `groq` | `llama-3.3-70b-versatile` | chave de API |
| `openai` | `gpt-4o-mini` | chave de API |
| `xai` | `grok-2-latest` | chave de API |
| `deepseek` | `deepseek-chat` | chave de API |
| `openrouter` | `openai/gpt-oss-120b` | chave de API |
| `ollama` | `llama3.1` | nenhuma (local) |
| `anthropic` | `claude-3-5-sonnet-latest` | chave de API |
| `custom` | você informa | conforme o serviço |

Observações:

- Os nomes e a disponibilidade dos modelos podem mudar nos provedores; no setup você pode trocar o modelo padrão.
- Para Ollama, baixe o modelo antes (por exemplo, `ollama pull llama3.1`) e mantenha o serviço rodando em `http://localhost:11434`.
- Opcionalmente, configure um `LLM_FAST_MODEL` mais barato/rápido para `ask`, `chat` e `review`.

---

## Uso

### Perguntar e executar com permissão: `ask`

```bash
git-ai-assist ask "como resetar o último commit?"
```

A resposta é curta e em português quando a pergunta é em português. Se houver um bloco de comandos, o Git AI Assist mostra os comandos detectados e pergunta antes de executar:

```text
Comandos detectados:
  $ git reset --soft HEAD~1

Executar agora? (y/n) [n]:
```

Para executar sem perguntar — use com cuidado — rode:

```bash
git-ai-assist ask -y "como descartar o último commit?"
```

A forma `git-ai-assist -y ask "..."` também funciona.

### Conversar no terminal: `chat`

```bash
git-ai-assist chat
```

Digite `exit`, `quit`, `q` ou pressione Ctrl-D para sair. A conversa mantém as últimas mensagens da sessão em memória.

### Commit e relatório diário

```bash
# Gera a mensagem; por padrão, pede confirmação antes de commitar
git-ai-assist gen-commit

# Contexto extra opcional
git-ai-assist gen-commit "corrige o login quando o token expira"

# Relatório do dia
git-ai-assist gen-report "também investiguei a timeout da API de pagamentos"
```

Aliases: `commit` para `gen-commit` e `report` para `gen-report`.

### Pull Request, revisão, explicação e changelog

```bash
# Descrição de PR comparando a branch atual com main
git-ai-assist gen-pr main

# Revisão das alterações atuais (staged, não staged e novos arquivos)
git-ai-assist review

# Explicação de um commit em linguagem simples
git-ai-assist explain HEAD
git-ai-assist explain HEAD~1

# Changelog entre refs; sem argumentos, usa a última tag ou a raiz
git-ai-assist changelog v1.0.0 HEAD
```

Se a base informada ao `gen-pr` não existir, o assistente procura `main`/`master` e branches remotas equivalentes, depois cai para `HEAD~1` ou para o início do histórico.

### Ver alterações e histórico

```bash
git-ai-assist see-alt
git-ai-assist history
```

`see-alt` (alias `changes`) mostra status e diffs que seriam enviados como contexto. Arquivos de lock, logs e binários comuns são omitidos ou apenas marcados.

---

## Tabela de comandos

| Comando | Descrição |
|---|---|
| `git-ai-assist init` | Configura o projeto atual. |
| `git-ai-assist config` | Reconfigura o provedor global de forma interativa. |
| `git-ai-assist config show` | Mostra a configuração efetiva, com a chave mascarada. |
| `git-ai-assist config set CHAVE=VALOR` | Altera chaves específicas da configuração global. |
| `git-ai-assist providers` | Lista provedores, autenticação e modelo padrão. |
| `git-ai-assist doctor` | Diagnóstico de dependências, repositório, configuração e API. |
| `git-ai-assist gen-commit [nota]` | Gera mensagem de commit (alias: `commit`). |
| `git-ai-assist gen-report [nota]` | Gera relatório diário (alias: `report`). |
| `git-ai-assist gen-pr [base] [nota]` | Gera descrição de Pull Request (alias: `pr`). |
| `git-ai-assist review [nota]` | Revisa as alterações atuais. |
| `git-ai-assist explain [ref] [nota]` | Explica um commit em linguagem simples. |
| `git-ai-assist changelog [de] [até]` | Gera changelog em Markdown. |
| `git-ai-assist ask [-y] "pergunta"` | Responde de forma curta e executa comandos somente com permissão (ou com `-y`). |
| `git-ai-assist chat` | Conversa interativa no terminal. |
| `git-ai-assist see-alt` | Mostra status e diffs atuais (alias: `changes`). |
| `git-ai-assist history` | Mostra o histórico de comandos da ferramenta. |
| `git-ai-assist --help` / `--version` | Ajuda / versão instalada. |

Opções globais:

| Opção | Descrição |
|---|---|
| `-y`, `--yes` | Em `ask`, executa os comandos detectados sem perguntar. |
| `--model MODELO` | Sobrescreve o modelo somente naquela execução. |
| `-h`, `--help` | Mostra a ajuda. |
| `-v`, `--version` | Mostra a versão. |

---

## Segurança e privacidade

- A configuração global é salva com permissões `600`; mesmo assim, **nunca** versione `config.env` nem compartilhe sua chave de API.
- `config show` mascara a chave (por exemplo: `gsk_...7890`).
- Os comandos `gen-commit`, `gen-report`, `review` e similares enviam ao provedor o contexto das alterações (status e diffs). Isso pode incluir trechos do seu código: revise a política de privacidade e retenção do provedor escolhido.
- Em `ask`, nenhum comando é executado sem a sua confirmação, exceto quando você usa `-y`. Revise sempre os comandos — principalmente resets, remoções e operações destrutivas.
- A configuração do projeto fica em `.git-ai-assist/` e pode ser adicionada ao `.gitignore` durante o `init`.

---

## Problemas comuns

```bash
git-ai-assist doctor
```

O `doctor` ajuda a identificar ausência de `git`/`curl`/`jq`, falta de configuração, chave inválida e falhas de rede/modelo.

- **Chave não configurada**: rode `git-ai-assist config`.
- **Ollama não responde**: verifique se o serviço está ativo e se o modelo foi baixado (`ollama pull llama3.1`).
- **“Nenhuma alteração detectada”**: rode `git status` e confirme que há mudanças rastreadas ou novos arquivos não ignorados.
- **Ref inválida em `explain`/`changelog`**: use uma branch, tag ou hash existente (`git log --oneline` ajuda a conferir).

---

## Desenvolvimento

```bash
git clone https://github.com/leandroleonard/git-ai-assist.git
cd git-ai-assist
bash -n git-ai-assist.sh
bash -n install.sh
./git-ai-assist.sh --help
```

O projeto segue Conventional Commits nas mensagens de commit:

```bash
git commit -m "feat: adiciona suporte ao provedor X"
```

---

## Licença

Este projeto está sob a **MIT License**. Veja [`LICENSE`](LICENSE) para os detalhes.
