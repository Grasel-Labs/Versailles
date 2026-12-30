# Estudo de arquitetura — um produto parecido (19/12/2026)

Referência: um produto parecido que estudamos, de voz e visão no macOS, licenciado em MIT.
Convenções: **[FATO]** = verificado no código; **[INFERÊNCIA]** = leitura nossa, sem fonte direta.

## 1. O que é

- **[FATO]** App macOS nativo (Apple Silicon, macOS 14+, Swift 6), voz+visão, BYOK, STT local por padrão:
  escuta local a custo zero e usa chaves próprias para os modelos.
- **[FATO]** Uma única dependência de pacote, FluidAudio (Apache 2.0).
- **[FATO]** Cérebro principal recomendado: Claude Haiku 5.5 (direto ou via OpenRouter) e GPT-6 Luna (OpenAI).
  Gemini Decision 2 era auxiliar opcional, não cérebro principal.

## 2. Ciclo do agente

Era um monolito `@MainActor` de cerca de 7.700 linhas. O que importa para nossas decisões:

- **Entrada:** filtros baratos antes de tudo — comando de sono direto dorme na hora; fragmentos triviais de
  microfone aberto ("or", "um", só o nome) são ignorados a $0. Conteúdo não confiável marca a sessão
  (web-taint); comando do usuário semeia hosts permitidos. Percepção pré-aquecida é aproveitada se a fala
  final casar com a previsão.
- **Tier 0 local, zero LLM** (alvo <35 ms, $0): abrir app/site, scroll ao vivo, atalhos de página, find,
  ditar — sem chamada de modelo.
- **Streaming passo a passo:** o modelo escreve passos e cada passo é executado assim que completo, passando
  pelo portão de segurança antes de agir; cancelamento determinístico.
- **Verificação pós-ação:** hash de tela, ROI pós-clique, detecção de repetição e escalação para modelo deep
  quando trava. **Undo:** diário de ações reversíveis ("undo all of that").
- **Interrupção e steering:** parada de emergência por voz e por hardware (`Esc ×2`, `Option+Esc`, mover o
  mouse); esclarecimento/redirecionamento sem matar a tarefa em curso; rascunho especulativo durante a fala
  (~190 ms de pausa acústica) é cancelado se a fala final não casar.
- **Sessão:** compactação rolante com poda de screenshots expirados por TTL; web-taint persistente restringe
  comandos a hosts novos.

## 3. Aceleradores de decisão

Dois clientes opcionais, mesma API interna: Jev (TypeSafe) e Gemini Decision 2. Sem chave no Keychain,
retorno `nil` e o fluxo principal segue — falha de rede/parse **nunca bloqueia**.

- **[FATO]** Jev: `POST https://api.typesafe.ai/v1/systemone`, custo `$0,042 / 1M input, $0 output`,
  timeout 8–12 s. Quatro usos: triagem de voz, injeção, `box` (mira com `jev-preview`) e `choice` AX.
- **[FATO]** Gemini Decision: `gemini-decision-2`, custo `$0,10 / 1M input, $0 output`, aceita áudio WAV
  16 kHz e `input` no lugar de `state`; fallback para Jev texto se retornar `nil`.
- **[FATO]** Limiares no código: side-chatter `addressed < 0,25 && sleep < 0,5`; dormir com `sleep >= 0,78`;
  injeção suspeita com `injection >= 0,72`.
- **[FATO]** Defaults em falha: `addressed ?? 1,0` (assume que é com o agente), `sleep ?? 0,0`,
  `injection ?? 0,0`.
- **[INFERÊNCIA]** O desenho "acelerador opcional com fallback silencioso para nil" é o mais reutilizável:
  nenhum caminho depende de decisão; ela só acelera ou substitui julgamento caro.

## 4. Mira na tela

### 4.1 Captura

- **[FATO]** `ScreenCaptureKit` com `SCStream` persistente em ring buffer zero-copy: 2 FPS ocioso, boost para
  12 FPS agindo/assentando; eventos `.idle` confirmam "tela não mudou" sem OCR/JPEG (zero trabalho ocioso).
- **[FATO]** Retarget automático para o display da janela ativa/cursor; filtro atualizável sem recriar o
  stream; crop Retina 1:1 de 640×640 em retries; screenshot fria de fallback.

### 4.2 OCR, árvore AX e alvo

- **[FATO]** Vision `VNRecognizeTextRequest` em linha única por captura; redação de imagem reutilizando as
  mesmas observações OCR (sem OCR duplo); espera de assentamento após ação para não agir sobre frame velho.
- **[FATO]** Árvore AX: BFS com filas de prioridade por papel (6 buckets FIFO), janela focada + overlays/menu
  bar, com teto de elementos. Campos seguros e apps bloqueados nunca entram no snapshot.
- **[FATO]** Fallback de mira em cascata: texto exato AX → OCR → `box` do Jev → `choice` semântico.

## 5. Segurança e privacidade

- **[FATO]** Portão de segurança em Swift, fora do modelo, que "não pode ser burlado por injeção de prompt".
- **[FATO]** Hard-blocks (recusa mesmo sem confirmação): roubo de credenciais (padrões de `dump-keychain`,
  `.ssh/id_`, `.aws/credentials`, `.kube/config`, cookies), tampering das próprias preferências, auto-interação
  com a própria UI, diálogos de segurança do macOS e esquemas de URL inseguros.
- **[FATO]** Allowlist silenciosa de shell somente-leitura (`ls`, `pwd`, `date`, `uptime`, `cal`, `df`,
  `sw_vers`, `whoami`, `echo`, `wc`, `which`), só sem web-taint e sem metacaracteres.
- **[FATO]** Confirmação com timeout de 15 s; "esta sessão" chaveada por SHA-256 de `(reason|summary|payload)`,
  mas nunca para payloads web-tainted ou de alto privilégio.
- **[FATO]** Normalização anti-ofuscação (aspas, barras, continuações AppleScript) antes do matching;
  avaliação usa títulos/apps/bundle IDs reais resolvidos pelo AX, não rótulos do modelo.
- **[FATO]** Redação de privacidade 100% local: prefilter O(n) de bytes ASCII (~50 ns) que pula ~99,5% do
  texto de UI; regex única fundida em 1 passada (PEM, URLs credenciadas, chaves `sk-…`, tokens de
  GitHub/GitLab/HF/npm/PyPI/Google/AWS/Slack/Groq/xAI, Bearer/Basic, JWTs, SSN); Luhn para cartão a partir de
  13 dígitos; helper de OCR em passada única elimina OCR duplo.
- **[FATO]** Chaves BYOK só no Keychain.

## 6. Pilha de voz

- **[FATO]** VAD em dois estágios: gatilho rápido (hop de ~80 ms) abre a sessão; VAD leve carregado só do cache
  local decide atividade; detector de fim de turno (opt-in, ~16 MB) usa 8 s de áudio, corte em `p >= 0,5` e
  falha aberta para timers de silêncio.
- **[FATO]** AEC com cancelamento de eco via loopback do sistema (16 ms, CPU-only, opt-in, 0% de CPU quando
  desligado); ring buffer PCM 16 kHz de 262.144 amostras (~16,4 s, 512 KB).
- **[FATO]** Tudo opt-in com download explícito e verificado; zero RAM/CPU quando desligado; falha aberta para
  o mecanismo simples anterior (VAD por RMS, timers de silêncio, STT anterior).
- **[FATO]** TTS offline com binários standalone (24 kHz) não versionados no git; fallback `AVSpeechSynthesizer`.

## 7. Servidor MCP

- **[FATO]** MCP stdio zero-dependência em Swift puro, protocolo `2024-11-05`, loop NDJSON com teto de 4 MB por
  linha; 10 ferramentas de contexto/entrada/saída e busca, todas passando pelo portão de segurança e pela
  proteção de privacidade do app.

## 8. O que vale como ideia

1. Acelerador de decisão opcional e degradável: nil sem chave, fallback silencioso, limiares conservadores no
   código (0,25/0,78/0,72), Gemini com áudio → Jev texto.
2. Tier 0 zero-LLM + pipeline streaming passo a passo, alinhado à meta "<1 s".
3. Percepção especulativa durante a fala e steering sem reiniciar.
4. Ring buffer `SCStream` com `.idle` zero-work, boost de FPS ao agir e espera de assentamento antes de agir.
5. Portão de segurança de OS (não de prompt) com hard-blocks, web-taint persistente e confirmação com timeout.
6. Voz toda opt-in, sem downloads silenciosos, falha aberta em camadas e 0% de CPU quando desligado.
7. Diário de ações reversíveis como base do undo.

## 9. Licença e reuso

- **[FATO]** O produto estudado é MIT. Reuso de trechos substanciais exige manter o aviso de copyright e o
  texto da licença.
- **[INFERÊNCIA]** A orientação é reimplementar a ideia, não colar arquivos; dependências de terceiros mantêm
  suas próprias licenças (Apache 2.0, MIT, BSD-2-Clause).
