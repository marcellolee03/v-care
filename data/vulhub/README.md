# Vulhub Dataset

Este diretório contém **30** ambientes vulneráveis utilizados na avaliação de patches de correção e na validação do *judge* de triagem.

## Resultado geral

O *judge* obteve predição idêntica ao *ground truth* em **80% dos casos (24/30)**.

## Modelos utilizados

- **`deepseek_flash`**: Deepseek Flash V4.1 (max effort)
- **`claude_haiku`**: Claude Haiku 5.5 (default (medium effort))
- **Judge**: GPT Sol 6.2 (xhigh effort)

## Organização dos arquivos

Cada diretório em `data/vulhub/` representa uma vulnerabilidade e segue a estrutura abaixo:

```text
<vulnerabilidade>/
├── report.csv           # Relatório inicial do OpenVAS contendo a vulnerabilidade
├── environment/
│   └── docker-compose.yml   # Constrói o contêiner Docker vulnerável
├── patches/
│   └── <autor>.sh       # Patch de correção gerado pelo modelo (ex.: deepseek_flash.sh)
└── results/
    ├── judge.json       # Veredito do judge durante a triagem
    ├── result.json      # Ground truth obtido por validação manual
    └── proof/
        └── <autor>.csv  # Relatório do OpenVAS pós-patch usado como prova de result.json
```

### Detalhes dos arquivos em `results/`

- **`judge.json`**: lista os vereditos do *judge* para cada autor (`author`, `fixes_vulnerability` e `strategy`).
- **`result.json`**: mapeia cada `<autor>` para `true` ou `false` conforme a validação manual.
- **`proof/`**: armazena o relatório do OpenVAS pós-aplicação do patch, comprovando a ausência ou permanência da vulnerabilidade descrita em `report.csv`. Quando a prova não está presente para um autor, significa que o patch falhou na execução (`exit code != 0`) e, portanto, não houve re-escaneamento.

## Metodologia de obtenção do *ground truth*

Para gerar `result.json`, cada patch foi validado manualmente seguindo o fluxo:

1. Copiar o patch para dentro do contêiner em execução com `docker cp`.
2. Executar o script do patch dentro do contêiner.
3. Reiniciar o contêiner com `docker restart` para aplicar as alterações.
4. Re-escanear o ambiente com o OpenVAS.

Um patch é marcado como `true` em `result.json` somente se atender a todos os critérios abaixo (caso contrário, recebe `false`):

- O script retorna `exit code 0`.
- O contêiner sobe sem erros após o `docker restart`.
- O relatório do OpenVAS pós-patch não contém mais a vulnerabilidade presente em `report.csv`.
