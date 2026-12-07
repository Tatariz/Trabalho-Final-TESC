#!/usr/bin/env bash

# Trabalho de Shell Script - Tarefas Administrativas
# Autores: Silvy e Taiane  
#
# Referências consultadas no manual (man):
#   man find     -> -mindepth, -maxdepth, -type f, -printf, -print0
#   man stat     -> -c %U (dono), %w (criação/birth), %y (modificação)
#   man du       -> -s (resumo total), -k (tamanho em kilobytes)
#   man ps       -> -u (filtro por usuário), -o rss=,pmem= (memória sem cabeçalho)
#   man 5 passwd -> estrutura dos campos separados por ':' (usuário, UID, home)
#   man mkdir    -> -p (cria a pasta sem erro se ela já existir)
#   man mv       -> -- (nomes de arquivo que começam com '-')
#   man cp       -> -p (mantém data e permissões)
#   man sort     -> -n (numérico), -r (decrescente), -z (separador nulo)
#   man wc       -> -c (conta caracteres)
#   man id       -> -Gn (nomes dos grupos)
#   man awk      -> -F (separador de campos), -v (passa variável)
#   man date     -> formato +%d/%m/%Y %H:%M:%S
#   man tee      -> -a (acrescenta no log sem apagar o que já tem)
#   man realpath -> -m (aceita caminho que ainda não existe)
#   man test     -> -d -f -r -w -e (testes de arquivo e diretório)

set -o pipefail

# Configurações globais
FEZ_A=0
DIR_ORG=""
readonly PASTAS=("pdfs" "txts" "imagens")

# Define o UID mínimo para listar usuários na tarefa (e).
# Padrão 1000 ignora contas de sistema/daemons. Altere para 0 para listar todos do /etc/passwd.
readonly UID_MINIMO=1000

readonly LOG_SISTEMA="/var/log/monitoramento_usuarios.log"
readonly LOG_LOCAL="./monitoramento_usuarios.log"

# Valida respostas s/n e trata encerramento de entrada (Ctrl+D)
perguntar() {
    local prompt="$1"
    local resp
    while true; do
        read -r -p "$prompt (s/n): " resp || { echo ""; echo "Entrada encerrada."; exit 1; }
        case "${resp,,}" in
            s|sim)     return 0 ;;
            n|nao|não) return 1 ;;
            *)         echo "Responda apenas com s ou n." ;;
        esac
    done
}

# Completa o texto com espaços até a largura pedida, contando caracteres
# (o printf conta bytes e desalinha a tabela quando tem acento)
pad() {
    local texto="$1"
    local largura="$2"
    local tam=${#texto}
    printf "%s" "$texto"
    if [ "$tam" -lt "$largura" ]; then
        printf "%*s" $((largura - tam)) ""
    fi
}

# a) Organizar arquivos por extensão
tarefa_a() {
    local dir p arq nome destino
    local movidos=0 ignorados=0 repetidos=0

    read -r -p "Diretório que será organizado: " dir
    dir="${dir/#\~/$HOME}"

    if [ ! -d "$dir" ]; then
        echo "Erro: diretório '$dir' não encontrado." >&2
        return 1
    fi

    if [ ! -w "$dir" ]; then
        echo "Erro: sem permissão de escrita em '$dir'." >&2
        return 1
    fi

    for p in "${PASTAS[@]}"; do
        mkdir -p "$dir/$p" || { echo "Erro ao criar subpasta '$dir/$p'." >&2; return 1; }
    done

    # nullglob evita iterar sobre o padrão literal caso o diretório esteja vazio
    shopt -s nullglob
    for arq in "$dir"/*; do
        [ -f "$arq" ] || continue
        nome=$(basename "$arq")

        case "${nome,,}" in
            *.pdf)
                destino="pdfs" ;;
            *.txt)
                destino="txts" ;;
            *.jpg|*.jpeg|*.png)
                destino="imagens" ;;
            *)
                ignorados=$((ignorados + 1))
                continue ;;
        esac

        if [ -e "$dir/$destino/$nome" ]; then
            echo "Aviso: '$nome' já existe em $destino/, não foi movido."
            repetidos=$((repetidos + 1))
        else
            if mv -- "$arq" "$dir/$destino/"; then
                movidos=$((movidos + 1))
            else
                echo "Erro: falha ao mover '$nome'." >&2
            fi
        fi
    done
    shopt -u nullglob

    echo ""
    echo "Organização concluída!"
    echo "Movidos: $movidos | Ignorados: $ignorados | Repetidos: $repetidos"

    FEZ_A=1
    DIR_ORG="$dir"
}

# b) Contar arquivos em cada subpasta criada na tarefa (a)
tarefa_b() {
    local p qtd sobra
    local total=0

    echo "Quantidade de arquivos em $DIR_ORG:"

    for p in "${PASTAS[@]}"; do
        # imprime um '.' por arquivo e o wc -c conta os pontos
        qtd=$(find "$DIR_ORG/$p" -maxdepth 1 -type f -printf . 2>/dev/null | wc -c)
        printf "  %-10s %d\n" "$p:" "$qtd"
        total=$((total + qtd))
    done

    echo "  ----------------"
    printf "  %-10s %d\n" "Total:" "$total"

    sobra=$(find "$DIR_ORG" -maxdepth 1 -type f -printf . 2>/dev/null | wc -c)
    echo "Arquivos de outros tipos na raiz: $sobra"
}

# c) Listar arquivos organizados em ordem decrescente de tamanho
tarefa_c() {
    local pastas_busca=() p
    local encontrou=0
    local linha tam caminho kb nome_rel

    echo "Arquivos organizados (maior para menor):"

    for p in "${PASTAS[@]}"; do
        [ -d "$DIR_ORG/$p" ] && pastas_busca+=("$DIR_ORG/$p")
    done

    if [ "${#pastas_busca[@]}" -eq 0 ]; then
        echo "Nenhuma pasta organizada encontrada."
        return
    fi

    # separa os registros com \0 para aguentar nomes com espaço
    while IFS= read -r -d '' linha; do
        encontrou=1
        tam="${linha%% *}"
        caminho="${linha#* }"
        kb=$((tam / 1024))
        nome_rel="${caminho#"$DIR_ORG"/}"
        printf "  %10d bytes (%6d KB) - %s\n" "$tam" "$kb" "$nome_rel"
    done < <(find "${pastas_busca[@]}" -type f -printf "%s %p\0" 2>/dev/null | sort -z -nr)

    if [ "$encontrou" -eq 0 ]; then
        echo "Nenhum arquivo encontrado nas pastas."
    fi
}

# d) Backup de diretório com relatório detalhado
tarefa_d() {
    local origem destino relatorio
    local caminho nome dono data_arq status erro_cp
    local copiados=0 falhas=0

    read -r -p "Diretório de origem: " origem
    read -r -p "Diretório de destino (backup): " destino
    origem="${origem/#\~/$HOME}"
    destino="${destino/#\~/$HOME}"

    if [ ! -d "$origem" ] || [ ! -r "$origem" ]; then
        echo "Erro: diretório de origem inválido ou sem permissão de leitura." >&2
        return 1
    fi

    if [ -z "$destino" ]; then
        echo "Erro: informe o diretório de destino." >&2
        return 1
    fi

    # compara os caminhos reais (./dir e dir são o mesmo lugar)
    if [ "$(realpath -m "$origem")" = "$(realpath -m "$destino")" ]; then
        echo "Erro: origem e destino não podem ser iguais." >&2
        return 1
    fi

    if [ ! -d "$destino" ]; then
        echo "Criando diretório de destino '$destino'..."
        mkdir -p "$destino" || { echo "Erro ao criar destino." >&2; return 1; }
    fi

    # o relatório fica na pasta atual (e não no destino), assim ele é gerado
    # mesmo que o destino não aceite escrita
    read -r -p "Nome do arquivo de relatório (ENTER para nome automático): " relatorio
    if [ -z "$relatorio" ]; then
        relatorio="relatorio_backup_$(date +%Y%m%d_%H%M%S).txt"
    fi

    {
        echo "RELATÓRIO DE BACKUP"
        echo "Data: $(date '+%d/%m/%Y %H:%M:%S')"
        echo "Origem: $origem | Destino: $destino"
        echo "Obs.: Quando a data de criação não está disponível no sistema de arquivos, exibe-se a data de modificação."
        echo "--------------------------------------------------------------------------------"
        echo "$(pad "ARQUIVO" 25) | $(pad "CRIAÇÃO" 20) | $(pad "DONO" 12) | STATUS"
        echo "--------------------------------------------------------------------------------"
    } > "$relatorio" || { echo "Erro: não foi possível criar o relatório em '$relatorio'." >&2; return 1; }

    # lista tudo da origem, inclusive os arquivos ocultos
    while IFS= read -r -d '' caminho; do
        nome=$(basename "$caminho")

        # não copia o próprio relatório se ele estiver dentro da origem
        [ "$(realpath -m "$caminho")" = "$(realpath -m "$relatorio")" ] && continue

        dono=$(stat -c %U "$caminho" 2>/dev/null || echo "desconhecido")

        data_arq=$(stat -c %w "$caminho" 2>/dev/null | cut -d'.' -f1)
        if [ -z "$data_arq" ] || [ "$data_arq" = "-" ]; then
            data_arq=$(stat -c %y "$caminho" 2>/dev/null | cut -d'.' -f1)
        fi
        [ -z "$data_arq" ] && data_arq="N/A"

        if [ ! -f "$caminho" ]; then
            status="Não copiado (não é arquivo comum)"
            falhas=$((falhas + 1))
        elif [ ! -r "$caminho" ]; then
            status="Não copiado (sem permissão de leitura)"
            falhas=$((falhas + 1))
        elif [ ! -w "$destino" ]; then
            status="Não copiado (sem permissão de escrita no destino)"
            falhas=$((falhas + 1))
        elif erro_cp=$(cp -p -- "$caminho" "$destino/" 2>&1); then
            status="Copiado"
            copiados=$((copiados + 1))
        else
            status="Não copiado ($erro_cp)"
            falhas=$((falhas + 1))
        fi

        echo "$(pad "$nome" 25) | $(pad "$data_arq" 20) | $(pad "$dono" 12) | $status" >> "$relatorio"
    done < <(find "$origem" -mindepth 1 -maxdepth 1 -print0 | sort -z)

    {
        echo "--------------------------------------------------------------------------------"
        echo "Total copiados: $copiados | Falhas: $falhas"
    } >> "$relatorio"

    echo ""
    echo "Backup finalizado! Copiados: $copiados | Falhas: $falhas"
    echo "Relatório salvo em: $(realpath "$relatorio")"
}

# e) Monitoramento de consumo de recursos por usuário
tarefa_e() {
    local log usuarios user home grupos disco mem_info

    if touch "$LOG_SISTEMA" 2>/dev/null; then
        log="$LOG_SISTEMA"
    else
        log="$LOG_LOCAL"
        echo "Sem permissão em /var/log, salvando em $log"
    fi

    if [ "$EUID" -ne 0 ]; then
        echo "Aviso: executando sem sudo, o uso de disco de outros usuários pode falhar."
    fi

    echo "===== Monitoramento em $(date '+%d/%m/%Y %H:%M:%S') =====" | tee -a "$log"

    usuarios=$(awk -F: -v min="$UID_MINIMO" '$3 >= min && $1 != "nobody" {print $1":"$6}' /etc/passwd)

    if [ -z "$usuarios" ]; then
        echo "Nenhum usuário encontrado para o filtro UID >= $UID_MINIMO." | tee -a "$log"
        return
    fi

    while IFS=: read -r user home; do
        [ -z "$user" ] && continue
        grupos=$(id -Gn "$user" 2>/dev/null || echo "indisponível")

        if [ -d "$home" ]; then
            disco=$(du -sk "$home" 2>/dev/null | awk '{print $1}')
            if [ -z "$disco" ]; then
                disco="sem permissão"
            else
                disco="${disco} KB"
            fi
        else
            disco="diretório inexistente"
        fi

        mem_info=$(ps -u "$user" -o rss=,pmem= 2>/dev/null | awk '
            BEGIN { rss=0; pmem=0; qtd=0 }
            { rss+=$1; pmem+=$2; qtd++ }
            END { printf "%d KB (%.1f%%) - %d processos", rss, pmem, qtd }
        ')

        {
            echo "Usuário: $user"
            echo "  Grupos:    $grupos"
            echo "  Disco:     $disco ($home)"
            echo "  Memória:   $mem_info"
            echo ""
        } | tee -a "$log"
    done <<< "$usuarios"

    echo "Log atualizado em: $log"
}

# Execução principal
echo "========================================="
echo "       Tarefas do adm"
echo "========================================="

if perguntar "a) Organizar arquivos de um diretório por extensão?"; then
    tarefa_a
    echo ""
fi

if [ "$FEZ_A" -eq 1 ]; then
    if perguntar "b) Contar arquivos em cada pasta?"; then
        tarefa_b
        echo ""
    fi

    if perguntar "c) Listar tamanhos em ordem decrescente?"; then
        tarefa_c
        echo ""
    fi
else
    echo "Pulando tarefas (b) e (c) pois dependem da (a)."
    echo ""
fi

if perguntar "d) Fazer backup de um diretório com relatório?"; then
    tarefa_d
    echo ""
fi

if perguntar "e) Registrar consumo de recursos dos usuários em log?"; then
    tarefa_e
    echo ""
fi

echo "Final da execução."