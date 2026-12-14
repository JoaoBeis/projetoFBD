"""Acesso a dados da Fantasy Handball.

Toda a lógica de negócio vive no SQL Server (UDFs, Stored Procedures, triggers e
views). Aqui só há: leituras (views/UDFs/tabelas) e chamadas às SPs. Qualquer
violação de regra volta como pyodbc.Error (ver session.db_error_message).
"""
from datetime import date, datetime

from persistence.session import call_proc, call_proc_rows, fetch_all, fetch_one

_JOGADOR_SELECT = """
    SELECT j.id_jogador, pe.primeiro_nome, pe.apelido, pe.data_nasc, j.nome_pais,
           j.altura, j.peso, j.valor_mercado, j.id_clube, c.nome AS clube_nome,
           j.id_posicao, po.nome AS posicao_nome, po.sigla AS posicao_sigla
    FROM dbo.jogador AS j
    INNER JOIN dbo.pessoa  AS pe ON pe.id_pessoa  = j.id_jogador
    INNER JOIN dbo.clube   AS c  ON c.id_clube    = j.id_clube
    INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
"""


# ------------------------------------------------------------------------------
# Utilizadores e autenticação
# ------------------------------------------------------------------------------
def get_user_by_id(id_utilizador: int) -> dict | None:
    return fetch_one(
        "SELECT id_utilizador, username, email FROM dbo.utilizador WHERE id_utilizador = ?",
        (id_utilizador,),
    )


def get_user_for_login(username_ou_email: str) -> dict | None:
    return fetch_one(
        "SELECT id_utilizador, username, email, password_hash "
        "FROM dbo.utilizador WHERE username = ? OR email = ?",
        (username_ou_email, username_ou_email),
    )


def register_user(username: str, email: str, password_hash: str, nome_plantel: str) -> dict:
    return call_proc(
        "pr_RegistarUtilizador",
        (username, email, password_hash, nome_plantel),
        outputs=(("id_utilizador", "INT"), ("id_plantel", "INT")),
    )


# ------------------------------------------------------------------------------
# Plantel
# ------------------------------------------------------------------------------
def get_plantel_by_user(id_utilizador: int) -> dict | None:
    return fetch_one("SELECT * FROM dbo.vw_PlantelResumo WHERE id_utilizador = ?", (id_utilizador,))


def get_plantel(id_plantel: int) -> dict | None:
    return fetch_one("SELECT * FROM dbo.vw_PlantelResumo WHERE id_plantel = ?", (id_plantel,))


def rename_plantel(id_plantel: int, nome_plantel: str) -> None:
    call_proc("pr_RenomearPlantel", (id_plantel, nome_plantel))


def plantel_players(id_plantel: int) -> list[dict]:
    return fetch_all(
        "SELECT * FROM dbo.udf_JogadoresPlantel(?) ORDER BY e_titular DESC, e_capitao DESC, apelido",
        (id_plantel,),
    )


def get_seleciona(id_plantel: int, id_jogador: int) -> dict | None:
    return fetch_one(
        "SELECT e_titular, e_capitao FROM dbo.seleciona WHERE id_plantel = ? AND id_jogador = ?",
        (id_plantel, id_jogador),
    )


def market_players(id_plantel: int) -> list[dict]:
    return fetch_all(
        _JOGADOR_SELECT
        + " WHERE NOT EXISTS (SELECT 1 FROM dbo.seleciona AS s"
        "                     WHERE s.id_plantel = ? AND s.id_jogador = j.id_jogador)"
        " ORDER BY j.valor_mercado DESC, pe.apelido",
        (id_plantel,),
    )


def tatica_bloqueada() -> bool:
    return bool(fetch_one("SELECT dbo.udf_TaticaBloqueada() AS bloqueada")["bloqueada"])


def add_player(id_plantel: int, id_jogador: int) -> None:
    call_proc("pr_AdicionarJogadorPlantel", (id_plantel, id_jogador))


def remove_player(id_plantel: int, id_jogador: int) -> None:
    call_proc("pr_RemoverJogadorPlantel", (id_plantel, id_jogador))


def toggle_titular(id_plantel: int, id_jogador: int) -> None:
    call_proc("pr_ToggleTitular", (id_plantel, id_jogador))


def set_captain(id_plantel: int, id_jogador: int, e_capitao: bool) -> None:
    call_proc("pr_DefinirCapitao", (id_plantel, id_jogador, 1 if e_capitao else 0))


# ------------------------------------------------------------------------------
# Ligas
# ------------------------------------------------------------------------------
def list_ligas(id_plantel: int | None) -> list[dict]:
    return fetch_all(
        """
        SELECT l.id_liga, l.nome, l.e_privada, l.nome_pais, l.id_utilizador,
               (SELECT COUNT(*) FROM dbo.participa_liga AS pl WHERE pl.id_liga = l.id_liga) AS total_participantes,
               CASE WHEN EXISTS (SELECT 1 FROM dbo.participa_liga AS pl
                                 WHERE pl.id_liga = l.id_liga AND pl.id_plantel = ?)
                    THEN 1 ELSE 0 END AS inscrito
        FROM dbo.liga AS l
        ORDER BY l.id_liga
        """,
        (id_plantel if id_plantel is not None else -1,),
    )


def get_liga(id_liga: int) -> dict | None:
    return fetch_one(
        "SELECT id_liga, nome, e_privada, nome_pais, id_utilizador FROM dbo.liga WHERE id_liga = ?",
        (id_liga,),
    )


def create_liga(nome, e_privada, codigo_acesso, nome_pais, id_utilizador) -> int:
    out = call_proc(
        "pr_CriarLiga",
        (nome, 1 if e_privada else 0, codigo_acesso, nome_pais, id_utilizador),
        outputs=(("id_liga", "INT"),),
    )
    return out["id_liga"]


def join_liga(id_plantel: int, id_liga: int, codigo_acesso: str | None) -> None:
    call_proc("pr_InscreverLiga", (id_plantel, id_liga, codigo_acesso))


def classificacao(id_liga: int, id_jornada: int | None) -> list[dict]:
    """Ordem = pontos totais (até à jornada indicada) desc; a posição é o índice na lista."""
    return fetch_all(
        "SELECT * FROM dbo.udf_ClassificacaoLigaJornada(?, ?) ORDER BY pontos_totais DESC, id_plantel",
        (id_liga, id_jornada),
    )


def ligas_do_plantel(id_plantel: int) -> list[dict]:
    """Ligas do plantel com a sua posição e pontos (para a página inicial)."""
    ligas = fetch_all(
        "SELECT l.id_liga, l.nome AS nome_liga FROM dbo.participa_liga AS pl "
        "INNER JOIN dbo.liga AS l ON l.id_liga = pl.id_liga WHERE pl.id_plantel = ? ORDER BY l.id_liga",
        (id_plantel,),
    )
    for liga in ligas:
        tabela = fetch_all(
            "SELECT id_plantel, pontos_totais FROM dbo.vw_ClassificacaoLiga "
            "WHERE id_liga = ? ORDER BY pontos_totais DESC, id_plantel",
            (liga["id_liga"],),
        )
        liga["posicao"] = next((i for i, r in enumerate(tabela, 1) if r["id_plantel"] == id_plantel), None)
        liga["pontos"] = next((r["pontos_totais"] for r in tabela if r["id_plantel"] == id_plantel), 0)
    return ligas


# ------------------------------------------------------------------------------
# Jogadores, clubes e tabelas de apoio
# ------------------------------------------------------------------------------
def list_jogadores() -> list[dict]:
    return fetch_all(
        """
        SELECT j.id_jogador, pe.primeiro_nome, pe.apelido, pe.data_nasc, j.nome_pais,
               j.altura, j.peso, j.valor_mercado, j.id_clube, c.nome AS clube_nome,
               j.id_posicao, po.nome AS posicao_nome, po.sigla AS posicao_sigla,
               ISNULL(SUM(pj.golos), 0) AS total_golos,
               ISNULL(SUM(pj.pontos_obtidos), 0) AS total_pontos
        FROM dbo.jogador AS j
        INNER JOIN dbo.pessoa  AS pe ON pe.id_pessoa  = j.id_jogador
        INNER JOIN dbo.clube   AS c  ON c.id_clube    = j.id_clube
        INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
        LEFT  JOIN dbo.vw_ParticipaJogoDetalhe AS pj ON pj.id_jogador = j.id_jogador
        GROUP BY j.id_jogador, pe.primeiro_nome, pe.apelido, pe.data_nasc, j.nome_pais,
                 j.altura, j.peso, j.valor_mercado, j.id_clube, c.nome,
                 j.id_posicao, po.nome, po.sigla
        ORDER BY pe.apelido, pe.primeiro_nome
        """
    )


def historico_jogos() -> list[dict]:
    rows = fetch_all(
        """
        SELECT pj.id_jogador, pj.id_jogo, pj.golos, pj.assistencias, pj.remates_falhados,
               pj.exclusoes_2min, pj.defesas_gr, pj.hpi, pj.pontos_obtidos,
               g.clube_casa, g.clube_fora, g.golos_casa, g.golos_fora
        FROM dbo.vw_ParticipaJogoDetalhe AS pj
        INNER JOIN dbo.vw_JogosDetalhe AS g ON g.id_jogo = pj.id_jogo
        ORDER BY g.data_hora DESC
        """
    )
    for r in rows:
        r["descricao_jogo"] = (
            f"{r['clube_casa']} {r['golos_casa']} - {r['golos_fora']} {r['clube_fora']}"
            if r["golos_casa"] is not None
            else f"{r['clube_casa']} vs {r['clube_fora']}"
        )
    return rows


def create_jogador(f: dict) -> int:
    out = call_proc(
        "pr_CriarJogador",
        (f["primeiro_nome"], f["apelido"], f["data_nasc"], f["nome_pais"], f["id_clube"], f["id_posicao"],
         f["altura"], f["peso"], f["valor_mercado"]),
        outputs=(("id_jogador", "INT"),),
    )
    return out["id_jogador"]


def update_jogador(id_jogador: int, f: dict) -> None:
    call_proc(
        "pr_EditarJogador",
        (id_jogador, f["primeiro_nome"], f["apelido"], f["data_nasc"], f["nome_pais"], f["id_clube"],
         f["id_posicao"], f["altura"], f["peso"], f["valor_mercado"]),
    )


def delete_jogador(id_jogador: int) -> None:
    call_proc("pr_EliminarJogador", (id_jogador,))


def list_clubes() -> list[dict]:
    return fetch_all(
        """
        SELECT c.id_clube, c.nome, c.cidade, c.emblema,
               pa.nome AS pavilhao_nome, pa.localidade AS pavilhao_localidade,
               pa.capacidade AS pavilhao_capacidade,
               (SELECT COUNT(*) FROM dbo.jogador AS j WHERE j.id_clube = c.id_clube) AS total_jogadores,
               CONCAT(pt.primeiro_nome, ' ', pt.apelido) AS treinador_nome,
               t.licenca AS treinador_licenca
        FROM dbo.clube AS c
        INNER JOIN dbo.pavilhao AS pa ON pa.id_pavilhao = c.id_pavilhao
        LEFT  JOIN dbo.treinador AS t ON t.id_clube = c.id_clube
        LEFT  JOIN dbo.pessoa AS pt ON pt.id_pessoa = t.id_treinador
        ORDER BY c.nome
        """
    )


def list_paises() -> list[dict]:
    return fetch_all("SELECT nome, sigla FROM dbo.pais ORDER BY nome")


def list_posicoes() -> list[dict]:
    return fetch_all("SELECT id_posicao, nome, sigla FROM dbo.posicao ORDER BY id_posicao")


# ------------------------------------------------------------------------------
# Jornadas, jogos e estatísticas
# ------------------------------------------------------------------------------
def list_jornadas() -> list[dict]:
    return fetch_all("SELECT id_jornada, numero_jornada, data_inicio, data_fim FROM dbo.jornada ORDER BY numero_jornada")


def jornadas_abertas() -> list[dict]:
    return fetch_all("SELECT * FROM dbo.vw_JornadasAbertas ORDER BY numero_jornada")


def proximo_numero_jornada() -> int:
    return fetch_one("SELECT ISNULL(MAX(numero_jornada), 0) + 1 AS n FROM dbo.jornada")["n"]


def create_jornada(numero: int, data_inicio: date, data_fim: date) -> int:
    out = call_proc("pr_CriarJornada", (numero, data_inicio, data_fim), outputs=(("id_jornada", "INT"),))
    return out["id_jornada"]


def list_jogos() -> list[dict]:
    return fetch_all("SELECT * FROM dbo.vw_JogosDetalhe ORDER BY numero_jornada, data_hora")


def jogos_jornada_atual() -> list[dict]:
    """Jogos da jornada atual (udf_JornadaAtual); se todas estiverem concluídas, os da última."""
    return fetch_all(
        """
        SELECT * FROM dbo.vw_JogosDetalhe
        WHERE id_jornada = ISNULL(dbo.udf_JornadaAtual(),
                                  (SELECT TOP 1 id_jornada FROM dbo.jornada ORDER BY numero_jornada DESC))
        ORDER BY data_hora
        """
    )


def get_jogo(id_jogo: int) -> dict | None:
    return fetch_one("SELECT * FROM dbo.vw_JogosDetalhe WHERE id_jogo = ?", (id_jogo,))


def list_arbitros() -> list[dict]:
    return fetch_all(
        "SELECT a.id_arbitro, CONCAT(p.primeiro_nome, ' ', p.apelido) AS nome, a.num_cedula "
        "FROM dbo.arbitro AS a INNER JOIN dbo.pessoa AS p ON p.id_pessoa = a.id_arbitro ORDER BY p.apelido"
    )


def arbitros_do_jogo(id_jogo: int) -> list[dict]:
    return fetch_all(
        "SELECT a.id_arbitro, CONCAT(p.primeiro_nome, ' ', p.apelido) AS nome, a.num_cedula "
        "FROM dbo.apita AS ap INNER JOIN dbo.arbitro AS a ON a.id_arbitro = ap.id_arbitro "
        "INNER JOIN dbo.pessoa AS p ON p.id_pessoa = a.id_arbitro WHERE ap.id_jogo = ? ORDER BY p.apelido",
        (id_jogo,),
    )


def stats_do_jogo(id_jogo: int) -> list[dict]:
    return fetch_all(
        "SELECT * FROM dbo.vw_ParticipaJogoDetalhe WHERE id_jogo = ? ORDER BY pontos_obtidos DESC, nome",
        (id_jogo,),
    )


def jogadores_dos_clubes(id_clube_casa: int, id_clube_fora: int) -> list[dict]:
    return fetch_all(
        _JOGADOR_SELECT + " WHERE j.id_clube IN (?, ?) ORDER BY c.nome, pe.apelido",
        (id_clube_casa, id_clube_fora),
    )


def schedule_game(id_jornada: int, data_hora: datetime, id_casa: int, id_fora: int, arbitro1: int, arbitro2: int) -> int:
    out = call_proc(
        "pr_AgendarJogo",
        (id_jornada, data_hora, id_casa, id_fora, arbitro1, arbitro2),
        outputs=(("id_jogo", "INT"),),
    )
    return out["id_jogo"]


def save_stats(id_jogo: int, id_jogador: int, s: dict) -> None:
    call_proc(
        "pr_RegistarEstatisticaJogo",
        (id_jogo, id_jogador, s["golos"], s["assistencias"], s["remates_falhados"], s["exclusoes_2min"],
         s["cartoes_vermelhos"], s["cartoes_azuis"], s["defesas_gr"], s["hpi"]),
    )

def atualizar_valores_mercado_jornada(id_jornada: int) -> list[dict]:
    return call_proc_rows("pr_AtualizarValoresMercadoJornada", (id_jornada,))