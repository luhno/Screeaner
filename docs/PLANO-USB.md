# Plano: o máximo do USB‑C

Ponto de partida: o benchmark de 28/11/2026.
- **Aparelhos:** Galaxy Tab S10+ (SM‑X810, Android 16) e MacBook Pro, ambos com o app 0.9.1.
- **Transmissão:** 2800×1752, H.264, 60 fps, encoder em baixa latência, limite por quadro, painel do tablet em 120 Hz.

## O que o relatório mostra

| Medida | Hoje | Meta |
|---|---|---|
| Mac → tela, média | 35,5 ms (p50 30,9 · p95 69,5) | ≤ 20 ms (p95 ≤ 30) |
| Toque → tela, ida e volta | 54,4 ms (ida 2,5 · volta 51,9) | ≤ 33 ms |
| Encode no Mac | ~17 ms por quadro, com picos de 66–73 ms | ≤ 7 ms |
| Decode no tablet | 7–9 ms (máx. 21) | ≤ 5 ms |
| Rede (ping/2) | 1–2 ms, com picos de ~20 ms | < 1 ms, sem picos |
| Bitrate | 1,7 Mbps em média (máx. ~10) | o que a imagem pedir: o USB aguenta 20× mais |

**Leituras:**

1. **O encoder é o maior custo.**
   - Com a tela em movimento (fps ≥ 55), a latência fica em 26–29 ms.
   - Desse total, ~17 ms são do encode, ~7,5 ms do decode e ~2 ms do transporte. O encode é cerca de 60% da latência.
2. **O primeiro quadro depois de uma pausa sai lento.**
   - Isso aparece nos instantes 172,0 · 177,8 · 207,8 · 224,7 · 228,7 · 235,9 s, sempre depois de segundos com 0 fps.
   - Nesses quadros, o encode sobe para 66–73 ms, o decode chega a 16–21 ms e a latência média vai a 57–80 ms.
   - É o padrão de hardware que desacelera os clocks quando fica ocioso, tanto no Mac quanto no tablet.
3. **O transporte pelo `adb` tem soluços.**
   - O ping dá saltos de ~20 ms em cerca de 30 segundos da sessão.
   - Os saltos aparecem também com a tela parada (34,3 · 195,4 · 213–214 s), então não vêm de carga: vêm do caminho `adb reverse` (adbd + servidor adb).
4. **Com conteúdo a ~25 fps e ~10 Mbps a latência sobe para 40–47 ms** (75–78, 84–87, 93–95 s).
   - Encode e decode não explicam: sobram ~13 ms entre o Mac terminar o quadro e o tablet receber.
   - Esse é outro indício de enfileiramento no `adb` quando os quadros ficam maiores.
5. **Picos com o encoder sobrecarregado.**
   - Nos instantes 225–229 s, o tablet recebeu 65–67 quadros/s numa transmissão de 60 fps.
   - O excedente são os re‑encodes de "refinamento" competindo com quadros novos pelo mesmo encoder.
6. **O painel de 120 Hz não é aproveitado:** a transmissão roda a 60 fps.
7. **A coluna `encode_ms` mostra só o último quadro de cada segundo.** É preciso média e máximo para medir direito.

## Fase 0 — Medir direito (pequena, primeiro) · ✅ na 0.10.0

Sem isso, as fases seguintes seriam no escuro.

- **Encode:** média e máximo por segundo, e não só o último quadro.
- **Fila antes do encoder:** quanto tempo o quadro do ScreenCaptureKit espera até o encode começar.
- **Fila de envio no Mac:** quanto tempo o quadro codificado espera no socket.
- **Exibição real no tablet:** com `MediaCodec.setOnFrameRenderedListener`, o horário em que o quadro **apareceu no painel**, e não só quando foi entregue à tela. A latência passa a ser a de verdade.
- **Primeiro quadro após pausa:** marcar esses quadros no CSV, para separar "frio" de "quente".
- **Parâmetros do decoder:** registrar os parâmetros de baixa latência que o decoder do tablet aceita (`getSupportedVendorParameters`, Android 12+).
- **Benchmark:** passa a testar também 120 fps e bitrates altos.

## Fase 1 — Ganhos rápidos, sem mudar o transporte

**Na 0.10.0:** 1.1, 1.2, 1.3, 1.7, a parte "sem economia de energia" do 1.4 e os parâmetros do fabricante do 1.5.
**Falta:** fatias e HEVC × H.264 (1.4, decidido pelo benchmark), `PerformanceHintManager` (1.5) e o perfil USB de bitrate alto (1.6).

O 1.6 espera a Fase 2 de propósito: a leitura 4 sugere que quadros maiores enfileiram no `adb`.

| # | O quê | Por quê (evidência) | Ganho esperado |
|---|---|---|---|
| 1.1 | **Manter o hardware "aquecido"** com a tela parada: re‑encodar o último quadro a cada ~150 ms. É um quadro P quase vazio, e o tablet decodifica e não mostra nada novo. | Leitura 2 | Elimina os 57–80 ms após pausas; o p95 cai muito |
| 1.2 | **Refinamento que nunca atrasa um quadro real:** só depois de ≥ 300 ms parado, cancelado se chegar conteúdo novo, e nunca na fila na frente de um quadro novo. | Leitura 5 | Remove os picos de 70–80 ms em movimento |
| 1.3 | **120 fps pelo USB** quando o painel é de 120 Hz e o encoder acompanha. Mede o tempo de encode e volta a 60 sozinho se não der. | Leitura 6 | −4 a −8 ms (espera de captura e de vsync pela metade) e movimento mais fluido |
| 1.4 | **Encoder mais rápido no Mac:** testar o efeito de "limite por quadro", fatias (slices), `MaximizePowerEfficiency = false` e HEVC × H.264 nesta combinação Mac + tablet. O benchmark escolhe. | Leitura 1 | −5 a −10 ms se o encode cair para ≤ 7 ms |
| 1.5 | **Decoder em baixa latência de verdade:** ativar os parâmetros do fabricante que o próprio aparelho declara (MediaTek no Tab S10+), além de pedir clock alto com `PerformanceHintManager` na thread de decode. | Leituras 1 e 2 | −2 a −4 ms de decode, sem decode frio |
| 1.6 | **Perfil USB automático:** pelo cabo, teto de 60–80 Mbps e qualidade mais alta, sem o bitrate adaptativo segurar à toa. A latência não piora porque o envio leva ~0,1 ms. | Bitrate médio de 1,7 Mbps num cabo de centenas | Texto e imagem mais nítidos |
| 1.7 | **Taxa de quadros da superfície no tablet:** `Surface.setFrameRate(120)` na SurfaceView, para o Android não baixar o painel quando o vídeo está parado. | Leitura 6 | Vsync sempre a 8,3 ms |

## Fase 2 — Trocar o `adb` por USB direto (a grande) · 🧪 experimental na 0.10.0

**Android Open Accessory (AOA).** O Mac fala com o tablet direto pelo USB, em transferências *bulk*, sem `adb`, sem adbd e sem TCP.

- **Latência:** acaba com os saltos de ~20 ms e com a espera dos quadros grandes (leituras 3 e 4). O transporte fica abaixo de 1 ms.
- **Mais simples para quem usa:** dispensa depuração USB, modo desenvolvedor e instalar `adb` no Mac. É só ligar o cabo. O Android pergunta uma vez "Abrir o Screeaner com este acessório?" (dá para marcar "sempre").
- **Mac:** framework IOUSBHost, que coloca o tablet em modo acessório e abre os endpoints.
- **Tablet:** `UsbManager.openAccessory`, que entrega os fluxos de entrada e saída.
- **O protocolo não muda:** as mesmas mensagens e a mesma criptografia, só outro "cano".
- **O `adb` continua de reserva** e o Wi‑Fi continua igual. A carga pelo cabo segue funcionando.
- **Esforço:** alto. **Risco:** médio, porque só dá para validar no seu hardware; vai precisar de algumas rodadas de teste.

**Teste barato antes da Fase 2:** se o tablet tiver *Ancoragem USB* (USB tethering), ative e rode o benchmark.
- Isso cria uma rede de verdade pelo cabo, e o app já funciona por ela sem mudar nada.
- Se os picos de 20 ms sumirem, fica confirmado que o culpado é o `adb`.

## PyroWave

O codec wavelet do Steam é o próximo passo depois do USB direto. Avaliação e plano em [PYROWAVE.md](PYROWAVE.md).

## Fase 3 — Polimento do caminho inteiro

- **Captura:** pedir quadros ao ScreenCaptureKit sem espera extra. Avaliar `CGDisplayStream` só para o display virtual, se a captura aparecer como gargalo na Fase 0.
- **Exibição:** soltar o quadro decodificado mirando o próximo vsync (`releaseOutputBuffer` com horário), em vez de "o quanto antes", para não perder um vsync por pouco.
- **Desenho com caneta:** mostrar o traço no tablet na hora, por cima do vídeo, até o quadro real chegar. Já há o cursor instantâneo; o traço viria pelo mesmo caminho.
- **Indicador de cabo:** mostrar se a conexão está em USB 2 ou USB 3, e avisar quando o cabo limita.

## Ordem sugerida

1. **Fase 0:** a medição melhor vai junto com o próximo release.
2. **Itens 1.1, 1.2, 1.3 e 1.7:** maior ganho com menor risco.
3. **Novo benchmark seu, por USB e com 120 fps.**
4. **Itens 1.4, 1.5 e 1.6:** com os números do benchmark.
5. **Teste de ancoragem USB, depois a Fase 2 (AOA).**
6. **Fase 3.**

**Meta do conjunto:**
- Mac → tela: de ~35 ms para ~18–20 ms em média, com o p95 abaixo de 30 ms.
- Toque → tela: de 54 ms para perto de 30 ms.

Pelo cabo, o Screeaner ficaria no nível de um monitor HDMI com conversor.
