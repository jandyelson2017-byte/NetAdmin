# NetAdmin

Diagnóstico de rede e análise de logs para Linux, desenvolvido como trabalho da
disciplina de Sistemas Operacionais Abertos (S.O.A.).

## Conteúdo

`netadmin.sh` reúne os módulos de diagnóstico e pode executar uma ou várias
verificações na mesma chamada. A saída é apresentada no terminal e também pode
ser salva em um relatório.

## Requisitos

- Bash 4 ou superior
- Linux
- Utilitários padrão: `awk`, `cut`, `date`, `grep`, `head`, `hostname`, `mktemp`,
  `sort`, `tee`, `uname`, `uniq` e `wc`
- `ip` para interfaces e rotas
- `ping` para conectividade
- `ss` para serviços e portas

Os comandos necessários são verificados quando cada módulo é solicitado.
Se um comando não estiver instalado, o script informa o problema e continua
as demais verificações.

## Uso

Na pasta do projeto, dê permissão de execução ao script:

```bash
chmod +x netadmin.sh
```

Execute os módulos desejados:

```bash
./netadmin.sh -i
./netadmin.sh -p 127.0.0.1
./netadmin.sh -s -c 8080
./netadmin.sh -l /var/log/nginx/access.log -o relatorio.txt
```

## Opções

| Opção | Descrição |
| --- | --- |
| `-i` | Mostra informações do servidor, interfaces, endereços IPv4/IPv6 e rota padrão. |
| `-p DESTINO` ou `-P DESTINO` | Envia quatro pacotes ICMP ao destino. A opção pode ser repetida. |
| `-s` | Lista portas TCP e UDP em escuta. |
| `-c PORTA` | Verifica se a porta está em escuta e mostra o endereço local. |
| `-l ARQUIVO` | Analisa um log de acesso Apache/Nginx no formato combinado. |
| `-o ARQUIVO` | Salva a saída das verificações em um relatório. |
| `-h` | Exibe a ajuda. |

Uma chamada aceita várias opções, por exemplo:

```bash
./netadmin.sh -i -p 192.168.1.1 -s -c 22 -o relatorio.txt
```

## Análise de logs

O módulo de logs reconhece linhas no formato combinado Apache/Nginx. O resumo
apresenta o total de registros válidos e inválidos, percentuais por faixa HTTP
(1xx a 5xx), códigos de status, quantidade de erros 4xx/5xx, média de IPs
distintos por hora, horários do primeiro e do último registro e listas de IPs,
métodos e recursos mais frequentes. Linhas inválidas são contabilizadas e até
cinco exemplos são exibidos.

## Resultados

- `SUCESSO`: a verificação foi concluída sem problemas.
- `ATENÇÃO`: a verificação foi concluída, mas encontrou uma condição que merece
  observação, como perda de pacotes ou linhas inválidas.
- `FALHA`: houve erro na verificação. A saída informa o motivo e o script
  termina com código diferente de zero.

O script não altera configurações da rede nem inicia ou encerra serviços.
