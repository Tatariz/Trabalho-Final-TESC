#!/bin/bash
#
# Trabalho de Shell Script - tarefas administrativas
# Nome: ______________________________
#
# O script pergunta (s/n) qual tarefa o usuário quer executar:
#   a) organizar os arquivos de um diretório por extensão
#   b) contar os arquivos de cada pasta criada na (a)
#   c) listar os tamanhos em ordem decrescente (também depende da (a))
#   d) backup de um diretório, com relatório
#   e) consumo de recursos por usuário, gravado em um log
#
# Como rodar:
#   chmod +x trabalho_admin.sh
#   ./trabalho_admin.sh          (a tarefa e funciona melhor com sudo)
#
# O que foi lido no man para fazer o trabalho:
#   man mkdir    -> -p (não dá erro se a pasta já existe)
#   man find     -> -maxdepth, -mindepth, -type f, -print0, -printf
#   man mv       -> uso do "--" para nomes que começam com "-"
#   man wc       -> -l (conta linhas)
#   man sort     -> -n (numérico), -r (decrescente), -z
#   man stat     -> -c com %U (dono), %w (criação) e %y (modificação)
#   man cp       -> -p (mantém data e permissões)
#   man test     -> -d -f -r -w -e
#   man 5 passwd -> campos do /etc/passwd (3 = UID, 6 = home)
#   man ps       -> -u e -o rss=,pmem=
#   man id       -> -Gn (nomes dos grupos)
#   man du       -> -s e -k
#   man awk, man date, man tee, man realpath

# ---------------------------------------------------------------
# variáveis globais
# ---------------------------------------------------------------

# as tarefas b e c só rodam se a (a) já tiver sido feita
ATIVIDADE_A_FEITA=0
DIR_ORGANIZADO=""

# pastas que a tarefa a cria dentro do diretório escolhido
PASTAS=(pdfs txts imagens)

# log da tarefa e (se não der pra escrever em /var/log vai pra pasta atual)
LOG_PADRAO="/var/log/monitoramento_usuarios.log"
LOG_LOCAL="./monitoramento_usuarios.log"

# só entram no monitoramento usuários com UID >= 1000 (usuários "de verdade")
UID_MINIMO=${UID_MINIMO:-1000}


# ---------------------------------------------------------------
# funções auxiliares
# ---------------------------------------------------------------

# faz uma pergunta s/n e repete até a resposta ser válida
# retorna 0 se for sim e 1 se for não
perguntar() {
    local resp
    while true; do
        read -r -p "$1 (s/n): " resp || { echo; echo "Entrada encerrada, saindo."; exit 1; }
        case "${resp,,}" in
            s|sim)       return 0 ;;
            n|nao|não)   return 1 ;;
            *)           echo "  Responda apenas com s ou n." ;;
        esac
    done
}

# devolve a data de criação do arquivo.
# alguns sistemas de arquivos não guardam essa data (o stat mostra "-"),
# nesse caso uso a data da última modificação e aviso ao lado
data_criacao() {
    local nasc
    nasc=$(stat -c %w -- "$1" 2>/dev/null)
    if [ -z "$nasc" ] || [ "$nasc" = "-" ]; then
        echo "$(stat -c %y -- "$1" 2>/dev/null | cut -d. -f1) (modif.)"
    else
        echo "$nasc" | cut -d. -f1
    fi
}


# completa o texto com espaços até a largura pedida.
# o printf %-30s conta bytes, então com acento (ção, é...) a coluna desalinha;
# aqui uso ${#1}, que conta caracteres
preencher() {
    local texto="$1" largura="$2" falta
    falta=$((largura - ${#texto}))
    [ "$falta" -lt 0 ] && falta=0
    printf '%s%*s' "$texto" "$falta" ""
}


# ---------------------------------------------------------------
# a) organizar arquivos por extensão
# ---------------------------------------------------------------
tarefa_a() {
    local dir arq nome destino pasta
    local movidos=0 ignorados=0 repetidos=0

    read -r -p "Diretório que será organizado: " dir
    dir="${dir/#\~/$HOME}"     # o read não expande o ~, então troco na mão
    dir="${dir%/}"

    if [ ! -d "$dir" ]; then
        echo "Erro: '$dir' não existe ou não é um diretório."
        return 1
    fi
    if [ ! -w "$dir" ]; then
        echo "Erro: sem permissão de escrita em '$dir'."
        return 1
    fi

    for pasta in "${PASTAS[@]}"; do
        mkdir -p "$dir/$pasta" || { echo "Erro ao criar $dir/$pasta"; return 1; }
    done

    # olho só os arquivos que estão direto no diretório (maxdepth 1),
    # assim não mexo em subpastas nem no que já foi organizado antes
    while IFS= read -r -d '' arq; do
        nome=$(basename "$arq")

        case "${nome,,}" in
            *.pdf)                destino="pdfs" ;;
            *.txt)                destino="txts" ;;
            *.jpg|*.jpeg|*.png)   destino="imagens" ;;
            *)                    ignorados=$((ignorados + 1)); continue ;;
        esac

        if [ -e "$dir/$destino/$nome" ]; then
            echo "  aviso: '$nome' já existe em $destino/, deixei onde estava."
            repetidos=$((repetidos + 1))
            continue
        fi

        if mv -- "$arq" "$dir/$destino/"; then
            movidos=$((movidos + 1))
        else
            echo "  erro ao mover '$nome'"
        fi
    done < <(find "$dir" -maxdepth 1 -type f -print0)

    echo
    echo "Organização concluída em $dir"
    echo "  arquivos movidos:            $movidos"
    echo "  de outros tipos (ficaram):   $ignorados"
    echo "  não movidos (nome repetido): $repetidos"

    ATIVIDADE_A_FEITA=1
    DIR_ORGANIZADO="$dir"
}


# ---------------------------------------------------------------
# b) quantidade de arquivos em cada pasta
# ---------------------------------------------------------------
tarefa_b() {
    local pasta qtd total=0 sobra

    echo "Arquivos em cada pasta de $DIR_ORGANIZADO:"
    for pasta in "${PASTAS[@]}"; do
        qtd=$(find "$DIR_ORGANIZADO/$pasta" -maxdepth 1 -type f | wc -l)
        printf "  %-10s %d\n" "$pasta" "$qtd"
        total=$((total + qtd))
    done
    echo "  ----------------"
    printf "  %-10s %d\n" "total" "$total"

    # o que sobrou solto no diretório (extensões que não são tratadas)
    sobra=$(find "$DIR_ORGANIZADO" -maxdepth 1 -type f | wc -l)
    echo "  (e mais $sobra arquivo(s) de outros tipos no diretório principal)"
}


# ---------------------------------------------------------------
# c) tamanhos em ordem decrescente
# ---------------------------------------------------------------
tarefa_c() {
    local pasta lista tam caminho kb
    local pastas=()

    for pasta in "${PASTAS[@]}"; do
        pastas+=("$DIR_ORGANIZADO/$pasta")
    done

    # %s = tamanho em bytes, %p = caminho. o tamanho vem primeiro pro sort -n funcionar
    lista=$(find "${pastas[@]}" -maxdepth 1 -type f -printf '%s\t%p\n' | sort -nr)

    if [ -z "$lista" ]; then
        echo "Não há arquivos nas pastas organizadas."
        return 0
    fi

    echo "Arquivos organizados, do maior para o menor:"
    while IFS=$'\t' read -r tam caminho; do
        kb=$(awk -v t="$tam" 'BEGIN { printf "%.1f", t / 1024 }')
        printf "  %12d bytes  (%9s KB)  %s\n" "$tam" "$kb" "${caminho#"$DIR_ORGANIZADO"/}"
    done <<< "$lista"
}


# -------------------------------------------------------------
# d) backup com relatório
# --------------------------------------------------------------
tarefa_d() {
    local origem destino relatorio arq nome dono criacao motivo erro status
    local itens=() copiados=0 falhas=0

    read -r -p "Diretório de origem: " origem
    read -r -p "Diretório de destino (backup): " destino
    origem="${origem/#\~/$HOME}"; origem="${origem%/}"
    destino="${destino/#\~/$HOME}"; destino="${destino%/}"

    if [ ! -d "$origem" ]; then
        echo "Erro: origem '$origem' não existe ou não é um diretório."
        return 1
    fi
    if [ ! -r "$origem" ]; then
        echo "Erro: sem permissão de leitura na origem."
        return 1
    fi
    if [ -z "$destino" ]; then
        echo "Erro: o destino não foi informado."
        return 1
    fi
    if [ ! -d "$destino" ]; then
        echo "O destino não existe, vou criar '$destino'."
        mkdir -p "$destino" || { echo "Erro: não consegui criar o destino."; return 1; }
    fi
    if [ "$(realpath "$origem")" = "$(realpath "$destino")" ]; then
        echo "Erro: origem e destino são o mesmo diretório."
        return 1
    fi

    read -r -p "Nome do relatório (ENTER para um nome automático): " relatorio
    if [ -z "$relatorio" ]; then
        relatorio="relatorio_backup_$(date +%Y%m%d_%H%M%S).txt"
    fi

    # monto a lista antes de criar o relatório, pra ele não entrar no backup
    # caso eu esteja dentro do diretório de origem
    while IFS= read -r -d '' arq; do
        itens+=("$arq")
    done < <(find "$origem" -mindepth 1 -maxdepth 1 -print0 | sort -z)

    {
        echo "RELATÓRIO DE BACKUP"
        echo "Gerado em: $(date '+%d/%m/%Y %H:%M:%S')"
        echo "Origem:    $origem"
        echo "Destino:   $destino"
        echo "Obs: (modif.) = o sistema de arquivos não guarda a data de criação,"
        echo "     então foi usada a data da última modificação."
        echo
        echo "$(preencher "ARQUIVO" 30) | $(preencher "CRIAÇÃO" 32) | $(preencher "DONO" 12) | SITUAÇÃO"
        printf -- "-%.0s" {1..100}; echo
    } > "$relatorio" || { echo "Erro: não consegui criar o relatório '$relatorio'."; return 1; }

    for arq in "${itens[@]}"; do
        nome=$(basename "$arq")
        dono=$(stat -c %U -- "$arq" 2>/dev/null)
        criacao=$(data_criacao "$arq")
        motivo=""

        # testo os motivos de falha antes de tentar copiar
        if [ ! -f "$arq" ]; then
            motivo="não é arquivo regular (diretório ou arquivo especial)"
        elif [ ! -r "$arq" ]; then
            motivo="sem permissão de leitura"
        elif [ ! -w "$destino" ]; then
            motivo="destino sem permissão de escrita"
        else
            # se mesmo assim o cp falhar (disco cheio etc.) guardo a mensagem dele
            erro=$(cp -p -- "$arq" "$destino/" 2>&1) || motivo="falha no cp: $erro"
        fi

        if [ -z "$motivo" ]; then
            status="copiado"
            copiados=$((copiados + 1))
        else
            status="NÃO copiado - $motivo"
            falhas=$((falhas + 1))
        fi

        echo "$(preencher "$nome" 30) | $(preencher "$criacao" 32) | $(preencher "$dono" 12) | $status" >> "$relatorio"
    done

    {
        echo
        echo "Total de itens: ${#itens[@]}  |  copiados: $copiados  |  não copiados: $falhas"
    } >> "$relatorio"

    echo
    echo "Backup concluído: $copiados copiado(s) e $falhas não copiado(s)."
    echo "O relatório foi gravado em: $(realpath "$relatorio")"
}


# ---------------------------------------------------------------
# e) consumo de recursos por usuário
# ---------------------------------------------------------------
tarefa_e() {
    local log usuario home grupos disco mem_kb mem_pct procs agora
    local achou=0

    # tento o /var/log; se não tiver permissão uso um log na pasta atual
    if touch "$LOG_PADRAO" 2>/dev/null; then
        log="$LOG_PADRAO"
    else
        log="$LOG_LOCAL"
        echo "Sem permissão em $LOG_PADRAO, vou gravar em $log"
    fi

    if [ "$EUID" -ne 0 ]; then
        echo "Aviso: rodando sem root. O consumo de disco de outros usuários"
        echo "       pode sair vazio ou incompleto (tente com sudo)."
    fi

    agora=$(date '+%d/%m/%Y %H:%M:%S')
    echo "===== Monitoramento de usuários - $agora =====" | tee -a "$log"

    # filtro do /etc/passwd: UID >= UID_MINIMO e tira o "nobody"
    # saída: usuario:home
    while IFS=: read -r usuario home; do
        achou=1

        grupos=$(id -Gn "$usuario" 2>/dev/null)
        [ -z "$grupos" ] && grupos="(não encontrado)"

        # disco: tamanho do home em KB (pode ser parcial se faltar permissão)
        disco=$(du -sk "$home" 2>/dev/null | cut -f1)
        if [ -z "$disco" ]; then
            disco="indisponível"
        else
            disco="${disco} KB"
        fi

        # memória e processos: somo a coluna rss (KB) e pmem (%) dos processos
        # do usuário e conto as linhas
        read -r mem_kb mem_pct procs <<< "$(ps -u "$usuario" -o rss=,pmem= 2>/dev/null \
            | awk '{ k += $1; p += $2; n++ } END { printf "%d %.1f %d", k, p, n }')"

        {
            echo "Usuário:    $usuario"
            echo "  Grupos:     $grupos"
            echo "  Disco:      $disco em $home"
            echo "  Memória:    $mem_kb KB em uso ($mem_pct% da RAM)"
            echo "  Processos:  $procs em execução"
            echo
        } | tee -a "$log"
    done < <(awk -F: -v min="$UID_MINIMO" '$3 >= min && $1 != "nobody" { print $1 ":" $6 }' /etc/passwd)

    if [ "$achou" -eq 0 ]; then
        echo "Nenhum usuário com UID >= $UID_MINIMO foi encontrado." | tee -a "$log"
    fi

    echo "Log gravado em: $(realpath "$log")"
}


# ---------------------------------------------------------------
# programa principal
# ---------------------------------------------------------------
echo "================================================"
echo "   Tarefas administrativas"
echo "================================================"
echo "Responda s ou n para escolher o que será executado."
echo

if perguntar "a) Organizar arquivos de um diretório por extensão?"; then
    tarefa_a
    echo
fi

# b e c dependem da a
if [ "$ATIVIDADE_A_FEITA" -eq 1 ]; then
    if perguntar "b) Mostrar quantos arquivos existem em cada pasta?"; then
        tarefa_b
        echo
    fi
    if perguntar "c) Mostrar os tamanhos em ordem decrescente?"; then
        tarefa_c
        echo
    fi
else
    echo "As tarefas b e c só podem ser feitas depois da (a), então vou pular."
    echo
fi

if perguntar "d) Fazer backup de um diretório (com relatório)?"; then
    tarefa_d
    echo
fi

if perguntar "e) Registrar o consumo de recursos dos usuários em log?"; then
    tarefa_e
    echo
fi

echo "Fim."