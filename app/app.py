"""Handball Fantasy: aplicação Flask sobre SQL Server.

Toda a lógica de negócio (pontos, orçamento, resultados, regras do plantel e do
calendário) está no SQL Server; esta camada só valida a entrada, chama as SPs
(persistence/repository.py) e mostra as mensagens de erro da base de dados.
"""
import functools
from datetime import date, datetime

import pyodbc
from flask import Flask, abort, flash, g, redirect, render_template, request, session, url_for
from werkzeug.security import check_password_hash, generate_password_hash

from persistence import repository as repo
from persistence.session import admin_usernames, db_error_message, secret_key

app = Flask(__name__)
app.secret_key = secret_key()

MIN_PASSWORD = 6


# ==============================================================================
# SESSÃO, PERFIS E UTILITÁRIOS
# ==============================================================================
def current_user():
    """Utilizador da sessão (uma consulta por pedido)."""
    if "user" not in g:
        uid = session.get("user_id")
        g.user = repo.get_user_by_id(uid) if uid else None
        if uid and g.user is None:
            session.pop("user_id", None)
    return g.user


def is_admin(user=None) -> bool:
    user = user if user is not None else current_user()
    return bool(user) and user["username"].lower() in admin_usernames()


@app.context_processor
def inject_globals():
    user = current_user()
    return {"utilizador": user, "is_admin": is_admin(user)}


def login_required(view):
    @functools.wraps(view)
    def wrapper(*args, **kwargs):
        if not current_user():
            flash("Precisas de iniciar sessão para continuar.", "error")
            return redirect(url_for("login"))
        return view(*args, **kwargs)
    return wrapper


def admin_required(view):
    @functools.wraps(view)
    def wrapper(*args, **kwargs):
        user = current_user()
        if not user:
            flash("Precisas de iniciar sessão para continuar.", "error")
            return redirect(url_for("login"))
        if not is_admin(user):
            flash("Apenas administradores podem executar esta ação.", "error")
            return redirect(request.referrer or url_for("index"))
        return view(*args, **kwargs)
    return wrapper


def run_db(func, *args, success=None):
    """Executa uma operação na BD; mostra por flash a mensagem de erro do SQL Server."""
    try:
        result = func(*args)
    except pyodbc.Error as exc:
        flash(db_error_message(exc), "error")
        return False, None
    if success:
        flash(success, "success")
    return True, result


def form_int(name, default=None):
    value = request.form.get(name, "").strip()
    return int(value) if value.lstrip("-").isdigit() else default


def form_float(name, default=None):
    value = request.form.get(name, "").strip().replace(",", ".")
    try:
        return float(value) if value else default
    except ValueError:
        return default


def user_plantel():
    """Plantel do utilizador autenticado (1:1, criado em pr_RegistarUtilizador)."""
    plantel = repo.get_plantel_by_user(current_user()["id_utilizador"])
    if plantel is None:
        abort(404)
    return plantel


@app.errorhandler(404)
def not_found(_):
    return render_template("erro.html", titulo="Página não encontrada",
                           mensagem="O registo que procuras não existe."), 404


@app.errorhandler(pyodbc.Error)
def db_unavailable(exc):
    app.logger.exception("Erro de base de dados")
    return render_template("erro.html", titulo="Base de dados indisponível",
                           mensagem="Não foi possível comunicar com o SQL Server. Tenta novamente."), 503


# ==============================================================================
# PÁGINA INICIAL E AUTENTICAÇÃO
# ==============================================================================
@app.route("/")
def index():
    user = current_user()
    minhas_ligas, stats = [], None

    if user:
        plantel = repo.get_plantel_by_user(user["id_utilizador"])
        if plantel:
            minhas_ligas = repo.ligas_do_plantel(plantel["id_plantel"])
            posicoes = [l["posicao"] for l in minhas_ligas if l["posicao"]]
            stats = {
                "pontos_totais": plantel["pontos_acumulados"],
                "melhor_rank": f"#{min(posicoes)}" if posicoes else "-",
            }

    return render_template("index.html", minhas_ligas=minhas_ligas,
                           jogos_jornada=repo.jogos_jornada_atual(), stats_resumo=stats)


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        ident = request.form.get("username_ou_email", "").strip()
        password = request.form.get("password", "")
        row = repo.get_user_for_login(ident) if ident else None

        if row and check_password_hash(row["password_hash"], password):
            session.clear()
            session["user_id"] = row["id_utilizador"]
            flash(f"Bem-vindo, {row['username']}!", "success")
            return redirect(url_for("meu_plantel"))
        flash("Credenciais inválidas. Tenta novamente.", "error")

    return render_template("login.html", paises=repo.list_paises())


@app.route("/registar", methods=["POST"])
def registar():
    username = request.form.get("username", "").strip()
    email = request.form.get("email", "").strip()
    password = request.form.get("password", "")
    nome_plantel = request.form.get("nome_plantel", "").strip()

    if not (username and email and password and nome_plantel):
        flash("Todos os campos são obrigatórios.", "error")
        return redirect(url_for("login"))
    if len(password) < MIN_PASSWORD:
        flash(f"A palavra-passe tem de ter pelo menos {MIN_PASSWORD} caracteres.", "error")
        return redirect(url_for("login"))

    ok, out = run_db(repo.register_user, username, email,
                     generate_password_hash(password, method="pbkdf2:sha256"), nome_plantel)
    if not ok:
        return redirect(url_for("login"))

    session.clear()
    session["user_id"] = out["id_utilizador"]
    flash(f"Conta e Plantel '{nome_plantel}' criados com sucesso!", "success")
    return redirect(url_for("meu_plantel"))


@app.route("/logout")
def logout():
    session.clear()
    flash("Sessão terminada.", "success")
    return redirect(url_for("index"))


# ==============================================================================
# PLANTEL (1 UTILIZADOR <-> 1 PLANTEL)
# ==============================================================================
@app.route("/meu-plantel")
@login_required
def meu_plantel():
    plantel = user_plantel()
    return render_template(
        "plantel.html",
        plantel=plantel,
        jogadores_plantel=repo.plantel_players(plantel["id_plantel"]),
        mercado_jogadores=repo.market_players(plantel["id_plantel"]),
        clubes=repo.list_clubes(),
        posicoes=repo.list_posicoes(),
        modo_leitura=False,
        tatica_bloqueada=repo.tatica_bloqueada(),
    )


@app.route("/plantel/<int:id_plantel>")
def plantel_detalhe(id_plantel):
    plantel = repo.get_plantel(id_plantel)
    if plantel is None:
        abort(404)
    user = current_user()
    if user and plantel["id_utilizador"] == user["id_utilizador"]:
        return redirect(url_for("meu_plantel"))

    return render_template(
        "plantel.html",
        plantel=plantel,
        jogadores_plantel=repo.plantel_players(id_plantel),
        mercado_jogadores=[],
        clubes=[],
        posicoes=[],
        modo_leitura=True,
        tatica_bloqueada=False,
    )


@app.route("/meu-plantel/renomear", methods=["POST"])
@login_required
def renomear_plantel():
    nome = (request.form.get("nome_plantel") or request.form.get("nome") or "").strip()
    run_db(repo.rename_plantel, user_plantel()["id_plantel"], nome,
           success=f"Nome do plantel atualizado para '{nome}'!")
    return redirect(url_for("meu_plantel"))


@app.route("/meu-plantel/adicionar", methods=["POST"])
@login_required
def adicionar_jogador_plantel():
    id_jogador = form_int("id_jogador", 0)
    run_db(repo.add_player, user_plantel()["id_plantel"], id_jogador, success="Jogador contratado com sucesso!")
    return redirect(url_for("meu_plantel"))


@app.route("/meu-plantel/remover", methods=["POST"])
@login_required
def remover_jogador_plantel():
    id_jogador = form_int("id_jogador", 0)
    run_db(repo.remove_player, user_plantel()["id_plantel"], id_jogador,
           success="Jogador vendido! O valor de compra foi restituído ao orçamento disponível.")
    return redirect(url_for("meu_plantel"))


@app.route("/meu-plantel/toggle-titular", methods=["POST"])
@login_required
def toggle_titular():
    run_db(repo.toggle_titular, user_plantel()["id_plantel"], form_int("id_jogador", 0))
    return redirect(url_for("meu_plantel"))


@app.route("/meu-plantel/toggle-capitao", methods=["POST"])
@login_required
def toggle_capitao():
    id_plantel = user_plantel()["id_plantel"]
    id_jogador = form_int("id_jogador", 0)
    atual = repo.get_seleciona(id_plantel, id_jogador)
    if atual is None:
        flash("Jogador não encontrado no plantel.", "error")
    else:
        run_db(repo.set_captain, id_plantel, id_jogador, not atual["e_capitao"])
    return redirect(url_for("meu_plantel"))


# ==============================================================================
# LIGAS
# ==============================================================================
@app.route("/ligas")
def ligas():
    user = current_user()
    plantel = repo.get_plantel_by_user(user["id_utilizador"]) if user else None
    return render_template("ligas.html", ligas=repo.list_ligas(plantel["id_plantel"] if plantel else None),
                           paises=repo.list_paises())


@app.route("/ligas/criar", methods=["POST"])
@login_required
def criar_liga():
    nome = request.form.get("nome", "").strip()
    e_privada = request.form.get("e_privada") in ("1", "true", "True")
    codigo = request.form.get("codigo_acesso", "").strip() or None
    pais = request.form.get("nome_pais", "").strip() or None

    ok, id_liga = run_db(repo.create_liga, nome, e_privada, codigo, pais, current_user()["id_utilizador"],
                         success=f"Liga '{nome}' criada com sucesso! O teu plantel foi inscrito automaticamente.")
    return redirect(url_for("liga_detalhe", id_liga=id_liga) if ok else url_for("ligas"))


@app.route("/ligas/<int:id_liga>/entrar", methods=["POST"])
@login_required
def entrar_liga(id_liga):
    codigo = request.form.get("codigo_acesso", "").strip() or None
    ok, _ = run_db(repo.join_liga, user_plantel()["id_plantel"], id_liga, codigo,
                   success="Inscrição confirmada na liga!")
    return redirect(url_for("liga_detalhe", id_liga=id_liga) if ok else url_for("ligas"))


@app.route("/ligas/<int:id_liga>")
def liga_detalhe(id_liga):
    liga = repo.get_liga(id_liga)
    if liga is None:
        abort(404)

    jornadas = repo.list_jornadas()
    pedida = request.args.get("jornada", "")
    jornada_sel = int(pedida) if pedida.isdigit() and int(pedida) in {j["id_jornada"] for j in jornadas} else None

    user = current_user()
    plantel = repo.get_plantel_by_user(user["id_utilizador"]) if user else None

    return render_template(
        "liga_detalhe.html",
        liga=liga,
        classificacao=repo.classificacao(id_liga, jornada_sel),
        jornadas=jornadas,
        jornada_selecionada=jornada_sel,
        meu_plantel_id=plantel["id_plantel"] if plantel else None,
    )


# ==============================================================================
# JOGADORES (pessoa + jogador): consulta para todos; escrita só para admin
# ==============================================================================
def _jogador_form():
    return {
        "primeiro_nome": request.form.get("primeiro_nome", "").strip(),
        "apelido": request.form.get("apelido", "").strip(),
        "data_nasc": request.form.get("data_nasc", "").strip() or None,
        "nome_pais": request.form.get("nome_pais", "").strip(),
        "id_clube": form_int("id_clube"),
        "id_posicao": form_int("id_posicao"),
        "altura": form_int("altura"),
        "peso": form_float("peso"),
        "valor_mercado": form_float("valor_mercado", 0.0),
    }


@app.route("/jogadores")
def jogadores():
    return render_template(
        "jogadores.html",
        jogadores=repo.list_jogadores(),
        clubes=repo.list_clubes(),
        posicoes=repo.list_posicoes(),
        paises=repo.list_paises(),
        historico_jogos=repo.historico_jogos(),
    )


@app.route("/jogadores/criar", methods=["POST"])
@admin_required
def criar_jogador():
    f = _jogador_form()
    run_db(repo.create_jogador, f, success=f"Jogador {f['primeiro_nome']} {f['apelido']} registado com sucesso!")
    return redirect(url_for("jogadores"))


@app.route("/jogadores/<int:id_jogador>/editar", methods=["POST"])
@admin_required
def editar_jogador(id_jogador):
    run_db(repo.update_jogador, id_jogador, _jogador_form(), success="Dados do jogador atualizados!")
    return redirect(url_for("jogadores"))


@app.route("/jogadores/<int:id_jogador>/eliminar", methods=["POST"])
@admin_required
def eliminar_jogador(id_jogador):
    run_db(repo.delete_jogador, id_jogador, success="Registo do jogador eliminado com sucesso.")
    return redirect(url_for("jogadores"))


# ==============================================================================
# CLUBES
# ==============================================================================
@app.route("/clubes")
def clubes():
    por_clube = {}
    for j in repo.list_jogadores():
        por_clube.setdefault(j["id_clube"], []).append(j)
    return render_template("clubes.html", clubes=repo.list_clubes(), jogadores_por_clube=por_clube)


# ==============================================================================
# JOGOS, JORNADAS E ESTATÍSTICAS (agendamento e estatísticas só para admin)
# ==============================================================================
@app.route("/jogos")
def jogos():
    return render_template(
        "jogos.html",
        jornadas=repo.list_jornadas(),
        jornadas_abertas=repo.jornadas_abertas(),
        proximo_numero_jornada=repo.proximo_numero_jornada(),
        jogos=repo.list_jogos(),
        clubes=repo.list_clubes(),
        arbitros=repo.list_arbitros(),
        resumo_valorizacao=session.pop("resumo_valorizacao", None),
    )


@app.route("/jogos/jornadas/criar", methods=["POST"])
@admin_required
def criar_jornada():
    try:
        inicio = date.fromisoformat(request.form.get("data_inicio", ""))
        fim = date.fromisoformat(request.form.get("data_fim", ""))
    except ValueError:
        flash("Indica as datas de início e de fim da jornada.", "error")
        return redirect(url_for("jogos"))
    run_db(repo.create_jornada, form_int("numero_jornada", 0), inicio, fim, success="Jornada criada com sucesso!")
    return redirect(url_for("jogos"))


@app.route("/jogos/jornadas/atualizar-mercado", methods=["POST"])
@admin_required
def atualizar_mercado_jornada():
    id_jornada = form_int("id_jornada", 0)
    ok, rows = run_db(repo.atualizar_valores_mercado_jornada, id_jornada)
    if ok and rows is not None:
        # Converte Decimal para float para serialização JSON na sessão Flask
        session["resumo_valorizacao"] = [
            {
                "id_jogador": r["id_jogador"],
                "nome_jogador": r["nome_jogador"],
                "pontos_jornada": float(r["pontos_jornada"]),
                "valor_anterior": float(r["valor_anterior"]),
                "valor_novo": float(r["valor_novo"]),
                "variacao_pct": float(r["variacao_pct"]),
            }
            for r in rows
        ]
        flash(f"Valores de mercado atualizados para {len(rows)} jogadores!", "success")
    return redirect(url_for("jogos"))


@app.route("/jogos/criar", methods=["POST"])
@admin_required
def criar_jogo():
    try:
        data_hora = datetime.strptime(request.form.get("data_hora", ""), "%Y-%m-%dT%H:%M")
    except ValueError:
        flash("Indica a data e a hora do jogo.", "error")
        return redirect(url_for("jogos"))

    run_db(
        repo.schedule_game,
        form_int("id_jornada", 0), data_hora,
        form_int("id_clube_casa", 0), form_int("id_clube_fora", 0),
        form_int("id_arbitro1", 0), form_int("id_arbitro2", 0),
        success="Jogo agendado com sucesso (pavilhão atribuído automaticamente pelo clube visitado)!",
    )
    return redirect(url_for("jogos"))


@app.route("/jogos/<int:id_jogo>")
def jogo_detalhe(id_jogo):
    jogo = repo.get_jogo(id_jogo)
    if jogo is None:
        abort(404)

    stats = repo.stats_do_jogo(id_jogo)
    return render_template(
        "jogo_detalhe.html",
        jogo=jogo,
        arbitros_jogo=repo.arbitros_do_jogo(id_jogo),
        stats_casa=[s for s in stats if s["id_clube"] == jogo["id_clube_casa"]],
        stats_fora=[s for s in stats if s["id_clube"] == jogo["id_clube_fora"]],
        jogadores_participantes=(
            repo.jogadores_dos_clubes(jogo["id_clube_casa"], jogo["id_clube_fora"]) if is_admin() else []
        ),
    )


@app.route("/jogos/<int:id_jogo>/estatisticas", methods=["POST"])
@admin_required
def jogo_estatisticas(id_jogo):
    stats = {
        "golos": form_int("golos", 0),
        "assistencias": form_int("assistencias", 0),
        "remates_falhados": form_int("remates_falhados", 0),
        "exclusoes_2min": form_int("exclusoes_2min", 0),
        "cartoes_vermelhos": form_int("cartoes_vermelhos", 0),
        "cartoes_azuis": form_int("cartoes_azuis", 0),
        "defesas_gr": form_int("defesas_gr", 0),
        "hpi": form_float("hpi", 0.0),
    }
    run_db(repo.save_stats, id_jogo, form_int("id_jogador", 0), stats,
           success="Estatística gravada! Pontos, resultado e classificações foram recalculados pela base de dados.")
    return redirect(url_for("jogo_detalhe", id_jogo=id_jogo))


if __name__ == "__main__":
    app.run(debug=True)