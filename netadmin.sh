#!/bin/bash

set -u
set -o pipefail

PROGRAM_NAME=${0##*/}
REPORT_FILE=""
LOG_FILE=""
PING_TARGETS=()
CHECK_INTERFACES=0
LIST_PORTS=0
CHECK_PORT=""
CHECKS_RUN=0
CHECKS_SKIPPED=0
FAILURES=0
WARNINGS=0
REPORT_WRITE_FAILED=0
TEMP_DIR=""

usage() {
  cat <<EOF
Uso: $PROGRAM_NAME [opções]

Diagnóstico NetAdmin para Linux:
  -i              Exibe servidor, interfaces, endereços e rotas
  -p DESTINO      Testa conectividade com ping
  -P DESTINO      Alias de -p (pode ser repetido)
  -s              Lista portas TCP/UDP em escuta
  -c PORTA        Verifica se uma porta TCP/UDP está em escuta
  -l ARQUIVO      Analisa um log de acesso Apache/Nginx (formato combinado)
  -o ARQUIVO      Grava a saída do diagnóstico em um relatório
  -h              Exibe esta ajuda

Exemplos:
  $PROGRAM_NAME -i
  $PROGRAM_NAME -p 127.0.0.1 -s -c 8080
  $PROGRAM_NAME -l /var/log/nginx/access.log -o relatorio.txt
EOF
}

emit() {
  local message=$1

  if [[ -n "$REPORT_FILE" ]]; then
    if ! printf '%s\n' "$message" | tee -a -- "$REPORT_FILE"; then
      printf 'ERRO: não foi possível escrever no relatório: %s\n' "$REPORT_FILE" >&2
      REPORT_WRITE_FAILED=1
      return 1
    fi
  else
    printf '%s\n' "$message"
  fi
}

emit_error() {
  emit "ERRO: $1"
}

record_failure() {
  FAILURES=$((FAILURES + 1))
  emit "FALHA: $1"
}

record_warning() {
  WARNINGS=$((WARNINGS + 1))
  emit "ATENÇÃO: $1"
}

command_available() {
  command -v "$1" >/dev/null 2>&1
}

require_command() {
  local name=$1
  local context=$2

  if command_available "$name"; then
    return 0
  fi

  emit_error "comando obrigatório '$name' não encontrado; verificação não executada ($context)."
  CHECKS_SKIPPED=$((CHECKS_SKIPPED + 1))
  FAILURES=$((FAILURES + 1))
  return 1
}

prepare_report() {
  local report_dir

  [[ -z "$REPORT_FILE" ]] && return 0

  if ! command_available tee; then
    printf 'ERRO: comando obrigatório "tee" não encontrado; relatório não pode ser criado.\n' >&2
    return 1
  fi

  if [[ -n "$LOG_FILE" ]]; then
    if [[ "$LOG_FILE" == "$REPORT_FILE" ]] ||
      { [[ -e "$LOG_FILE" && -e "$REPORT_FILE" ]] && [[ "$LOG_FILE" -ef "$REPORT_FILE" ]]; }; then
      printf 'ERRO: o arquivo de log e o relatório não podem ser o mesmo arquivo.\n' >&2
      return 1
    fi
  fi

  report_dir=${REPORT_FILE%/*}
  [[ "$report_dir" == "$REPORT_FILE" ]] && report_dir="."

  if [[ ! -d "$report_dir" ]]; then
    printf 'ERRO: diretório do relatório não existe: %s\n' "$report_dir" >&2
    return 1
  fi

  if [[ -e "$REPORT_FILE" && ! -w "$REPORT_FILE" ]]; then
    printf 'ERRO: sem permissão para escrever o relatório: %s\n' "$REPORT_FILE" >&2
    return 1
  fi

  if ! : > "$REPORT_FILE"; then
    printf 'ERRO: não foi possível criar o relatório: %s\n' "$REPORT_FILE" >&2
    return 1
  fi
}

run_interfaces() {
  local host os_name current_date uptime_output link_output address_output route_output
  local line interface flags found_ipv4=0 found_ipv6=0 default_route=""

  CHECKS_RUN=$((CHECKS_RUN + 1))
  emit ""
  emit "=== Módulo 1: servidor e interfaces ==="

  if require_command hostname "informações do servidor"; then
    if host=$(hostname 2>&1); then
      emit "Servidor: $host"
    else
      record_failure "não foi possível consultar o nome do servidor: $host"
    fi
  fi

  if require_command date "data e hora do servidor"; then
    if current_date=$(date '+%Y-%m-%d %H:%M:%S %z' 2>&1); then
      emit "Data e hora: $current_date"
    else
      record_failure "não foi possível consultar a data e hora: $current_date"
    fi
  fi

  if require_command uname "sistema operacional"; then
    if os_name=$(uname -s 2>&1); then
      emit "Sistema operacional: $os_name"
    else
      record_failure "não foi possível consultar o sistema operacional: $os_name"
    fi
  fi

  if require_command uptime "tempo ligado do servidor"; then
    if uptime_output=$(uptime -p 2>&1); then
      emit "Tempo ligado: $uptime_output"
    else
      record_failure "não foi possível consultar o tempo ligado: $uptime_output"
    fi
  fi

  if ! require_command ip "interfaces, endereços e rotas"; then
    return
  fi

  if ! link_output=$(ip -o link show 2>&1); then
    record_failure "não foi possível consultar as interfaces: $link_output"
  elif [[ -z "$link_output" ]]; then
    record_warning "nenhuma interface de rede foi encontrada."
  else
    emit "Interfaces:"
    while IFS= read -r line; do
      interface=${line#*: }
      interface=${interface%%:*}
      interface=${interface%%@*}
      flags=${line#*<}
      flags=${flags%%>*}

      case ",$flags," in
        *,UP,*)
          emit "  $interface: ATIVA"
          ;;
        *)
          emit "  $interface: DESATIVADA"
          record_warning "a interface $interface está desativada."
          ;;
      esac
    done <<< "$link_output"
  fi

  if ! address_output=$(ip -o address show 2>&1); then
    record_failure "não foi possível consultar os endereços IP: $address_output"
  else
    emit "Endereços IP:"
    while read -r _ interface family address _; do
      [[ -z "${interface:-}" || -z "${family:-}" || -z "${address:-}" ]] && continue
      case "$family" in
        inet)
          found_ipv4=1
          emit "  $interface IPv4: $address"
          ;;
        inet6)
          found_ipv6=1
          emit "  $interface IPv6: $address"
          ;;
      esac
    done <<< "$address_output"

    if (( found_ipv4 == 0 )); then
      emit "  IPv4: NÃO CONFIGURADO"
      record_warning "nenhum endereço IPv4 está configurado."
    fi
    if (( found_ipv6 == 0 )); then
      emit "  IPv6: NÃO CONFIGURADO"
    fi
  fi

  if ! route_output=$(ip route show 2>&1); then
    record_failure "não foi possível consultar as rotas: $route_output"
  else
    while IFS= read -r line; do
      if [[ "$line" == default* ]]; then
        default_route=$line
        break
      fi
    done <<< "$route_output"

    if [[ -n "$default_route" ]]; then
      emit "Rota padrão: $default_route"
    else
      emit "Rota padrão: NÃO CONFIGURADA"
      record_warning "não existe rota padrão para redes externas."
    fi
  fi
}

run_ping() {
  local target=$1
  local output status lower loss

  CHECKS_RUN=$((CHECKS_RUN + 1))
  emit ""
  emit "=== Módulo 2: conectividade ==="
  emit "Destino: $target"

  if [[ -z "$target" || "$target" == -* ]]; then
    record_failure "destino de ping inválido: '$target'."
    return
  fi

  if ! require_command ping "teste de conectividade com $target"; then
    return
  fi

  if output=$(ping -c 4 -W 2 "$target" 2>&1); then
    status=0
  else
    status=$?
  fi
  emit "$output"

  lower=${output,,}
  if [[ "$lower" == *"name or service not known"* ||
    "$lower" == *"temporary failure in name resolution"* ||
    "$lower" == *"unknown host"* ||
    "$lower" == *"could not find host"* ]]; then
    record_failure "nome não resolvido (código 2)."
    return
  fi

  if [[ "$lower" == *"network is unreachable"* ||
    "$lower" == *"no route to host"* ||
    "$lower" == *"destination host unreachable"* ]]; then
    record_failure "rede inacessível (código 2)."
    return
  fi

  loss=""
  if [[ "$output" =~ ([0-9]+)%[[:space:]]+packet[[:space:]]+loss ]]; then
    loss=${BASH_REMATCH[1]}
  fi
  if (( status == 0 )); then
    if [[ "$loss" =~ ^[0-9]+$ ]] && (( loss > 0 )); then
      emit "Resultado: SUCESSO COM AVISO (perda de ${loss}% dos pacotes)."
      record_warning "o destino respondeu, mas houve perda de pacotes."
    else
      emit "Resultado: SUCESSO (código 0)."
    fi
  elif (( status == 1 )); then
    record_failure "sem resposta do destino (código 1)."
  else
    record_failure "FALHA: ping terminou com código $status."
  fi
}

run_port_list() {
  local output status

  CHECKS_RUN=$((CHECKS_RUN + 1))
  emit ""
  emit "=== Módulo 3: serviços e portas ==="

  if ! require_command ss "listagem de portas TCP/UDP"; then
    return
  fi

  if output=$(ss -tuln 2>&1); then
    emit "$output"
    emit "Resultado: listagem de portas em escuta concluída."
  else
    status=$?
    emit "$output"
    record_failure "não foi possível listar as portas (código $status)."
  fi
}

run_port_check() {
  local port=$1
  local output status matches endpoint protocol

  CHECKS_RUN=$((CHECKS_RUN + 1))
  emit ""
  emit "=== Módulo 3: verificação da porta $port ==="

  if [[ ! "$port" =~ ^[0-9]{1,5}$ ]] || (( 10#$port < 1 || 10#$port > 65535 )); then
    record_failure "porta inválida: '$port' (use um valor entre 1 e 65535)."
    return
  fi

  if ! require_command ss "verificação da porta $port"; then
    return
  fi
  if ! require_command awk "análise da porta $port"; then
    return
  fi

  if output=$(ss -tuln 2>&1); then
    status=0
  else
    status=$?
  fi

  if (( status != 0 )); then
    emit "$output"
    record_failure "não foi possível verificar a porta $port (código $status)."
    return
  fi

  matches=$(printf '%s\n' "$output" | awk -v port="$port" '$5 ~ (":" port "$")')
  if [[ -z "$matches" ]]; then
    emit "Porta $port: NÃO ENCONTRADA em escuta."
    record_warning "nenhum serviço TCP/UDP está em escuta na porta $port."
    return
  fi

  emit "Porta $port: ABERTA."
  while IFS=$'\t' read -r protocol endpoint; do
    [[ -z "$endpoint" ]] && continue
    case "$endpoint" in
      127.*:*|::1:*|\[::1\]:*)
        emit "  $protocol: $endpoint (acessível somente neste servidor)."
        ;;
      *)
        emit "  $protocol: $endpoint."
        ;;
    esac
  done < <(printf '%s\n' "$matches" | awk '{ print $1 "\t" $5 }')
}

need_temp_directory() {
  [[ -n "$TEMP_DIR" ]] && return 0

  if ! command_available mktemp; then
    emit_error "comando obrigatório 'mktemp' não encontrado; análise de log não executada."
    return 1
  fi

  if ! TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/netadmin.XXXXXX"); then
    emit_error "não foi possível criar diretório temporário para analisar o log."
    return 1
  fi
}

cleanup() {
  if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
    rm -rf -- "$TEMP_DIR"
  fi
}

run_log_analysis() {
  local command_name valid_file invalid_file status_file success_file
  local total invalid success_count percentage errors average_ips timestamps first_time last_time
  local status_counts status_1xx status_2xx status_3xx status_4xx status_5xx
  local range_percentages status_code_counts
  local top_ips top_error_ips top_methods top_resources invalid_examples
  local grep_status
  local required_commands=(awk cut grep head sort uniq wc)

  CHECKS_RUN=$((CHECKS_RUN + 1))
  emit ""
  emit "=== Módulo 4: análise de logs ==="
  emit "Arquivo: $LOG_FILE"

  if [[ ! -e "$LOG_FILE" ]]; then
    record_failure "arquivo de log não existe: $LOG_FILE."
    return
  fi
  if [[ ! -f "$LOG_FILE" || ! -r "$LOG_FILE" ]]; then
    record_failure "arquivo de log não é um arquivo legível: $LOG_FILE."
    return
  fi
  if [[ ! -s "$LOG_FILE" ]]; then
    record_warning "arquivo de log vazio; nenhum registro para analisar."
    return
  fi

  for command_name in "${required_commands[@]}"; do
    if ! require_command "$command_name" "análise do log"; then
      return
    fi
  done

  if ! need_temp_directory; then
    CHECKS_SKIPPED=$((CHECKS_SKIPPED + 1))
    FAILURES=$((FAILURES + 1))
    return
  fi

  valid_file=$TEMP_DIR/valid.tsv
  invalid_file=$TEMP_DIR/invalid.log
  status_file=$TEMP_DIR/status.txt
  success_file=$TEMP_DIR/success.txt

  if ! : > "$valid_file" || ! : > "$invalid_file"; then
    record_failure "não foi possível preparar arquivos temporários para analisar o log."
    return
  fi

  if ! awk -v valid_file="$valid_file" -v invalid_file="$invalid_file" '
    {
      ip = $1
      left_bracket = index($0, "[")
      right_bracket = index($0, "]")
      first_quote = index($0, "\"")

      if (ip == "" || left_bracket == 0 || right_bracket <= left_bracket ||
          first_quote == 0) {
        print $0 >> invalid_file
        next
      }

      request_tail = substr($0, first_quote + 1)
      second_quote_relative = index(request_tail, "\"")
      if (second_quote_relative == 0) {
        print $0 >> invalid_file
        next
      }

      request = substr(request_tail, 1, second_quote_relative - 1)
      request_fields = split(request, request_parts, " ")
      after_request = substr(request_tail, second_quote_relative + 1)
      sub(/^[[:space:]]+/, "", after_request)
      status_fields = split(after_request, status_parts, /[[:space:]]+/)
      date_value = substr($0, left_bracket + 1, right_bracket - left_bracket - 1)

      if (request_fields < 3 || request_parts[1] !~ /^[A-Z][A-Z0-9_-]*$/ ||
          request_parts[3] !~ /^HTTP\/[0-9.]+$/ ||
          status_fields < 1 || status_parts[1] !~ /^[1-5][0-9][0-9]$/ ||
          date_value == "") {
        print $0 >> invalid_file
        next
      }

      printf "%s\t%s\t%s\t%s\t%s\n", ip, date_value, request_parts[1],
        request_parts[2], status_parts[1] >> valid_file
    }
  ' "$LOG_FILE"; then
    record_failure "falha ao interpretar o arquivo de log."
    return
  fi

  total=$(wc -l < "$valid_file")
  invalid=$(wc -l < "$invalid_file")
  total=${total//[[:space:]]/}
  invalid=${invalid//[[:space:]]/}

  if (( total == 0 )); then
    emit "Registros válidos: 0"
    emit "Linhas inválidas: $invalid"
    record_failure "nenhuma linha válida no formato combinado Apache/Nginx."
    return
  fi

  if ! cut -f 5 "$valid_file" > "$status_file"; then
    record_failure "falha ao extrair códigos HTTP do log."
    return
  fi

  grep -E '^2[0-9][0-9]$' "$status_file" > "$success_file"
  grep_status=$?
  if (( grep_status > 1 )); then
    record_failure "falha ao filtrar os códigos HTTP de sucesso."
    return
  fi

  success_count=$(wc -l < "$success_file")
  success_count=${success_count//[[:space:]]/}
  percentage=$(awk -v successes="$success_count" -v records="$total" \
    'BEGIN { printf "%.2f", (successes / records) * 100 }')
  status_counts=$(awk -F '\t' '
    { counts[substr($5, 1, 1)]++ }
    END {
      printf "%d\t%d\t%d\t%d\t%d", counts[1] + 0, counts[2] + 0,
        counts[3] + 0, counts[4] + 0, counts[5] + 0
    }
  ' "$valid_file")
  IFS=$'\t' read -r status_1xx status_2xx status_3xx status_4xx status_5xx <<< "$status_counts"
  errors=$((status_4xx + status_5xx))
  range_percentages=$(awk -v total="$total" -v c1="$status_1xx" \
    -v c2="$status_2xx" -v c3="$status_3xx" -v c4="$status_4xx" \
    -v c5="$status_5xx" \
    'BEGIN {
      printf "1xx: %.2f%%, 2xx: %.2f%%, 3xx: %.2f%%, 4xx: %.2f%%, 5xx: %.2f%%",
        c1 / total * 100, c2 / total * 100, c3 / total * 100,
        c4 / total * 100, c5 / total * 100
    }')
  status_code_counts=$(cut -f 5 "$valid_file" | sort | uniq -c | sort -nr)
  average_ips=$(awk -F '\t' '
    {
      date_parts_count = split($2, date_parts, ":")
      hour = date_parts[1]
      if (date_parts_count > 1) hour = hour ":" date_parts[2]
      key = hour SUBSEP $1
      if (!(key in seen)) {
        seen[key] = 1
        ips_per_hour[hour]++
      }
    }
    END {
      for (hour in ips_per_hour) {
        total += ips_per_hour[hour]
        hours++
      }
      if (hours > 0) printf "%.2f", total / hours
      else printf "0.00"
    }
  ' "$valid_file")
  timestamps=$(awk -F '\t' 'NR == 1 { first = $2 } { last = $2 } END { print first "\t" last }' "$valid_file")
  IFS=$'\t' read -r first_time last_time <<< "$timestamps"

  top_ips=$(cut -f 1 "$valid_file" | sort | uniq -c | sort -nr | head -n 5)
  top_error_ips=$(awk -F '\t' '$5 ~ /^[45][0-9][0-9]$/ { print $1 }' "$valid_file" |
    sort | uniq -c | sort -nr | head -n 5)
  top_methods=$(cut -f 3 "$valid_file" | sort | uniq -c | sort -nr | head -n 5)
  top_resources=$(cut -f 4 "$valid_file" | sort | uniq -c | sort -nr | head -n 5)

  emit "Registros válidos: $total"
  emit "Registros HTTP 2xx: $success_count ($percentage%)"
  emit "Percentual por faixa HTTP: $range_percentages"
  emit "Códigos HTTP (quantidade, código):"
  emit "$status_code_counts"
  emit "Erros HTTP 4xx/5xx: $errors"
  emit "Média de IPs distintos por hora: $average_ips"
  emit "Primeiro registro no arquivo: $first_time"
  emit "Último registro no arquivo: $last_time"
  emit "IPs com mais acessos (quantidade, IP):"
  emit "$top_ips"
  emit "IPs com mais erros HTTP (quantidade, IP):"
  if [[ -n "$top_error_ips" ]]; then
    emit "$top_error_ips"
  else
    emit "  Nenhum erro HTTP 4xx/5xx."
  fi
  emit "Métodos mais usados (quantidade, método):"
  emit "$top_methods"
  emit "Recursos mais acessados (quantidade, recurso):"
  emit "$top_resources"

  if (( invalid > 0 )); then
    WARNINGS=$((WARNINGS + 1))
    emit "Linhas inválidas: $invalid"
    invalid_examples=$(head -n 5 "$invalid_file")
    if [[ -n "$invalid_examples" ]]; then
      emit "Exemplos de linhas inválidas (até 5):"
      emit "$invalid_examples"
    fi
  else
    emit "Linhas inválidas: 0"
  fi
}

parse_arguments() {
  local option

  while getopts ":ip:P:sc:l:o:h" option; do
    case "$option" in
      i) CHECK_INTERFACES=1 ;;
      p|P)
        if [[ -z "$OPTARG" ]]; then
          printf 'ERRO: a opção -%s exige um argumento não vazio.\n' "$option" >&2
          exit 2
        fi
        PING_TARGETS+=("$OPTARG")
        ;;
      s) LIST_PORTS=1 ;;
      c|l|o)
        if [[ -z "$OPTARG" ]]; then
          printf 'ERRO: a opção -%s exige um argumento não vazio.\n' "$option" >&2
          exit 2
        fi
        case "$option" in
          c) CHECK_PORT=$OPTARG ;;
          l) LOG_FILE=$OPTARG ;;
          o) REPORT_FILE=$OPTARG ;;
        esac
        ;;
      h)
        usage
        exit 0
        ;;
      :)
        printf 'ERRO: a opção -%s exige um argumento.\n' "$OPTARG" >&2
        usage >&2
        exit 2
        ;;
      \?)
        printf 'ERRO: opção inválida: -%s\n' "$OPTARG" >&2
        usage >&2
        exit 2
        ;;
    esac
  done

  shift $((OPTIND - 1))
  if (( $# > 0 )); then
    printf 'ERRO: argumento não reconhecido: %s\n' "$1" >&2
    usage >&2
    exit 2
  fi

  if (( CHECK_INTERFACES == 0 && ${#PING_TARGETS[@]} == 0 &&
    LIST_PORTS == 0 )) && [[ -z "$CHECK_PORT" && -z "$LOG_FILE" ]]; then
    printf 'ERRO: informe ao menos um módulo para executar.\n' >&2
    usage >&2
    exit 2
  fi
}

main() {
  local target

  parse_arguments "$@"

  if ! prepare_report; then
    exit 1
  fi

  emit "Relatório NetAdmin"
  if command_available date; then
    emit "Data e hora: $(date '+%Y-%m-%d %H:%M:%S %z')"
  else
    emit_error "comando obrigatório 'date' não encontrado; horário do relatório indisponível."
    FAILURES=$((FAILURES + 1))
  fi
  if command_available hostname; then
    emit "Servidor: $(hostname)"
  else
    emit_error "comando obrigatório 'hostname' não encontrado; servidor não identificado."
    FAILURES=$((FAILURES + 1))
  fi

  if (( CHECK_INTERFACES )); then
    run_interfaces
  fi

  for target in "${PING_TARGETS[@]}"; do
    run_ping "$target"
  done

  if (( LIST_PORTS )); then
    run_port_list
  fi

  if [[ -n "$CHECK_PORT" ]]; then
    run_port_check "$CHECK_PORT"
  fi

  if [[ -n "$LOG_FILE" ]]; then
    run_log_analysis
  fi

  emit ""
  emit "=== Resumo ==="
  emit "Verificações executadas: $CHECKS_RUN"
  emit "Verificações não executadas: $CHECKS_SKIPPED"
  emit "Falhas: $FAILURES"
  emit "Avisos: $WARNINGS"

  if (( REPORT_WRITE_FAILED )); then
    exit 1
  fi
  if (( FAILURES > 0 )); then
    exit 1
  fi
}

trap cleanup EXIT
main "$@"
