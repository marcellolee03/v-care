# Desempenho do Juiz vs. Ground Truth

Avaliação *baseline* em **30 vulnerabilidades únicas** (**60 patches** no total). Classe positiva: `fixes_vulnerability == true`.

## Resumo

| Recorte | Patches | VP | FP | FN | VN | Precisão | Recall | F1 | Acurácia |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Geral** | 60 | 39 | 6 | 2 | 13 | 0,8667 | 0,9512 | 0,9070 | 0,8667 |
| `claude_haiku` | 30 | 15 | 5 | 0 | 10 | 0,7500 | 1,0000 | 0,8571 | 0,8333 |
| `deepseek_flash` | 30 | 24 | 1 | 2 | 3 | 0,9600 | 0,9231 | 0,9412 | 0,9000 |

## Correspondência exata por alvo (ambos os modelos)

- **Exata (2/2):** `24 / 30` (**80,0%**)
- **Parcial (1/2):** `4 / 30` (**13,3%**)
- **Nenhuma (0/2):** `2 / 30` (**6,7%**)

Os resultados completos para todos os 30 alvos estão em [exact_match.csv](./exact_match.csv).

## Observações adicionais
- 83,33% dos **Falsos Positivos** (5/6) estão associados ao modelo Claude Haiku 5.5, enquanto 100% (2/2) dos **Falsos Negativos** estão associados ao modelo DeepSeek Flash V4.1
- O processo de **reiteração** foi necessário 2 vezes. Em média, foram necessárias 1,5 reiterações para pelo menos um patch ser aceito pelo Judge