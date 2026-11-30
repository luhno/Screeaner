# PyroWave no Screeaner: avaliação e plano

## O que é

O [PyroWave](https://github.com/Themaister/pyrowave) foi criado por Hans‑Kristian Arntzen (o "Themaister") e tem licença MIT. É o codec que a Valve colocou em beta no Remote Play do Steam.

- **Como comprime:** codifica cada quadro sozinho (intra‑only), com wavelets (CDF 9/7, parecido com o Motion JPEG 2000). Não usa a previsão entre quadros do H.264 e do HEVC.
- **Velocidade:** encode e decode rodam em compute shaders, abaixo de 1 ms por quadro mesmo em 4K.
- **Custo em banda:** gasta de 5 a 10 vezes mais. O Steam usa no mínimo 250 Mbit/s e recomenda rede gigabit cabeada.
- **Outra implementação:** existe o [emberwave](https://github.com/with-developer/emberwave), uma reescrita em Rust/WGSL sobre wgpu (Metal, Vulkan, DX12), também MIT e com o mesmo formato de bitstream. Ainda é um projeto pequeno (versão 0.x).

Fontes: [Phoronix](https://www.phoronix.com/news/Valve-Steam-Beta-Pyrowave), [Hardware Busters](https://hwbusters.com/news/valve-pyrowave-spends-250-mbit-s-to-kill-streaming-latency-and-every-frame-is-a-keyframe/), [blog do autor](https://themaister.net/blog/2025/06/16/i-designed-my-own-ridiculously-fast-game-streaming-video-codec-pyrowave/).

## Por que interessa

No benchmark USB de 28/11, encode e decode somavam ~25 ms dos ~28 ms de latência com a tela em movimento:
- **encode no Mac:** ~17 ms;
- **decode no tablet:** ~7,5 ms.

Com o PyroWave, os dois caem para ~1–2 ms somados. A latência Mac → tela ficaria perto de 5–8 ms mais a exibição, em vez de ~30.

Há outros ganhos:
- **Sem quadros grandes:** como todo quadro é independente, não existe "keyframe enorme".
- **Perdas isoladas:** um pacote perdido estraga no máximo um quadro, sem efeito cascata.
- **Mais nitidez:** texto e linhas finas ficam muito nítidos nos bitrates altos.

## O que impede hoje

1. **Banda.** 2800×1752 a 60–120 fps pede 250–500 Mbit/s.
   - **Pelo `adb`:** não aguenta. O benchmark já mostrou enfileiramento com quadros de ~10 Mbit/s.
   - **Pelo USB direto (AOA, Fase 2 do [plano USB](PLANO-USB.md)):** em USB 2.0 o teto prático é ~280–320 Mbit/s, apertado mas viável a 60 fps. Em USB 3 sobra banda.
   - **Pelo Wi‑Fi:** só em Wi‑Fi 6E/7 muito bom, e mesmo assim instável. Fica fora do escopo inicial.
2. **GPU nos dois lados.**
   - **Mac:** o PyroWave original roda em Vulkan, via MoltenVK, e o repositório tem um port para Metal. O emberwave já tem biblioteca pronta para macOS arm64 e um XCFramework para usar a partir do Swift.
   - **Tablet:** o PyroWave original documenta o build com Android NDK (arm64), em Vulkan. A GPU do Tab S10+ tem Vulkan 1.3.
3. **APIs ainda instáveis.** Tanto o PyroWave quanto o emberwave dizem que a API em C ainda pode mudar.

## Decisão: o PyroWave original nos dois lados

Olhando os repositórios por dentro, o original já resolve o Mac sem precisar do emberwave.

- **Mac:** o PyroWave original tem um port para Metal ([`metal/`](https://github.com/Themaister/pyrowave/tree/master/metal)) que não depende de mais nada.
  - Os shaders já vêm embutidos e a API em C recebe direto o IOSurface da captura, sem cópia.
  - Não precisa de Rust, Vulkan nem MoltenVK.
  - O próprio README do port diz que ele é cerca de 2× mais rápido que a versão Vulkan rodando no macOS.
  - Está copiado em `mac/Sources/PyroWaveMetal`, com a licença MIT.
- **Tablet:** a API em C do original, em Vulkan, compilada pelo NDK no build do app.
  - O `android/scripts/fetch-pyrowave.sh` baixa uma versão fixa do repositório.
  - O código está em `android/app/src/main/cpp`.
  - No Android, o decode usa o "caminho fragment", que o PyroWave recomenda para GPUs móveis.
- **emberwave:** fica como reserva. Ele gera o mesmo formato, então pode substituir qualquer um dos lados se for preciso.

## Plano

| Etapa | O quê | Resultado |
|---|---|---|
| P0 · prova de conceito · ✅ na 0.10.0 | O botão **Testar PyroWave**, no painel do tablet, pede ao Mac para codificar o quadro atual (60×, medindo). O quadro vai ao tablet, que o decodifica 60× na GPU e mostra os dois tempos. O resultado também é gravado na sessão. | Números reais. Decide se vale seguir. |
| P1 · depois da Fase 2 (AOA) | Novo codec `pyrowave`, combinado no hello e oferecido **só pelo cabo, com banda medida ≥ 300 Mbit/s**. O Mac codifica a partir da captura (IOSurface → textura) e o tablet decodifica direto para a superfície (Vulkan → `ANativeWindow`). | Perfil **Jogo** com codec PyroWave pelo USB. |
| P2 · rede | Opção experimental no Wi‑Fi 6E/7, com ajuste de bytes por quadro conforme a perda e degradação parcial do quadro em vez de pedir keyframe. | Experimental. |

**Por que a ordem é essa:** sem o USB direto não há banda. Por isso a Fase 2 do plano USB vem antes, e o P0 pode rodar em paralelo para confirmar o ganho.
