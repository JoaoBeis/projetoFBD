-- ============================================================================
-- 02_sp_functions.sql  -  UDFs e Stored Procedures (Fantasy Handball)
--
-- ORDEM DE EXECUCAO: 01_ddl -> 04_db_init -> normalizacao -> 02_sp_functions
--                    -> 03_triggers -> 05_any_other_matter
-- Re-executavel: cada objeto e apagado (IF OBJECT_ID ... DROP) e recriado.
-- Cada CREATE esta na sua propria batch (GO).
-- Convencoes: dbo.udf_ (funcoes), dbo.pr_ (procedures; nunca sp_).
--
-- DEFINICOES DE NEGOCIO USADAS NESTE FICHEIRO E NOS TRIGGERS:
--   * Jornada COMPLETA   : tem 9 jogos agendados (18 clubes / 2).
--   * Jornada ABERTA     : aceita novos jogos = menos de 9 jogos E nenhum jogo com
--                          resultados (participa_jogo). udf_JornadaAberta.
--   * Jornada CONCLUIDA  : completa e com resultados em TODOS os jogos.
--   * Jornada ATUAL      : a primeira jornada (por numero_jornada) nao concluida.
--                          So esta jornada e recalculada quando o plantel muda;
--                          as concluidas mantem o historico. udf_JornadaAtual.
--   * Tatica BLOQUEADA   : nao ha jornada atual OU a jornada atual ja tem resultados.
--                          Nesse periodo nao se alteram e_titular/e_capitao e as
--                          contratacoes entram como suplentes. Desbloqueia sozinha
--                          quando e criada uma nova jornada (sem resultados).
--                          udf_TaticaBloqueada.
-- ============================================================================
USE p3g2;
GO

-- Necessario porque seleciona e liga tem indices filtrados: as procedures e os
-- triggers guardam estas opcoes no momento da criacao.
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- 1. UDFs ESCALARES
-- ============================================================================

-- Constante: orcamento inicial de cada plantel
IF OBJECT_ID('dbo.udf_OrcamentoInicial', 'FN') IS NOT NULL DROP FUNCTION dbo.udf_OrcamentoInicial;
GO

CREATE FUNCTION dbo.udf_OrcamentoInicial()
RETURNS DECIMAL(12,2)
AS
BEGIN
    RETURN 100000000.00;
END;
GO

-- Constante: numero de jogos de uma jornada completa (18 clubes / 2)
IF OBJECT_ID('dbo.udf_MaxJogosJornada', 'FN') IS NOT NULL DROP FUNCTION dbo.udf_MaxJogosJornada;
GO

CREATE FUNCTION dbo.udf_MaxJogosJornada()
RETURNS INT
AS
BEGIN
    RETURN 9;
END;
GO

-- Pontos fantasy de um jogador num jogo (formula identica a calculations.py,
-- arredondada a 2 casas). Substitui a coluna derivada participa_jogo.pontos_obtidos.
IF OBJECT_ID('dbo.udf_CalcularPontosJogadorJogo', 'FN') IS NOT NULL DROP FUNCTION dbo.udf_CalcularPontosJogadorJogo;
GO

CREATE FUNCTION dbo.udf_CalcularPontosJogadorJogo (
    @golos             INT,
    @assistencias      INT,
    @remates_falhados  INT,
    @exclusoes_2min    INT,
    @cartoes_vermelhos INT,
    @cartoes_azuis     INT,
    @defesas_gr        INT,
    @hpi               DECIMAL(6,2)
)
RETURNS DECIMAL(8,2)
AS
BEGIN
    RETURN CAST(ROUND(
          4.0 * ISNULL(@golos, 0)
        + 2.0 * ISNULL(@assistencias, 0)
        - 1.0 * ISNULL(@remates_falhados, 0)
        - 2.0 * ISNULL(@exclusoes_2min, 0)
        - 5.0 * ISNULL(@cartoes_vermelhos, 0)
        - 3.0 * ISNULL(@cartoes_azuis, 0)
        + 3.0 * ISNULL(@defesas_gr, 0)
        + 0.1 * ISNULL(@hpi, 0.0)
    , 2) AS DECIMAL(8,2));
END;
GO

-- Orcamento restante = orcamento inicial - soma dos preco_compra do plantel
IF OBJECT_ID('dbo.udf_OrcamentoRestante', 'FN') IS NOT NULL DROP FUNCTION dbo.udf_OrcamentoRestante;
GO

CREATE FUNCTION dbo.udf_OrcamentoRestante (@id_plantel INT)
RETURNS DECIMAL(12,2)
AS
BEGIN
    DECLARE @usado DECIMAL(12,2);

    SELECT @usado = ISNULL(SUM(preco_compra), 0.00)
    FROM dbo.seleciona
    WHERE id_plantel = @id_plantel;

    RETURN dbo.udf_OrcamentoInicial() - @usado;
END;
GO

-- 1 se a jornada ainda aceita jogos (existe, < 9 jogos e sem resultados), 0 caso contrario
IF OBJECT_ID('dbo.udf_JornadaAberta', 'FN') IS NOT NULL DROP FUNCTION dbo.udf_JornadaAberta;
GO

CREATE FUNCTION dbo.udf_JornadaAberta (@id_jornada INT)
RETURNS BIT
AS
BEGIN
    DECLARE @aberta BIT = 0;

    IF EXISTS (SELECT 1 FROM dbo.jornada WHERE id_jornada = @id_jornada)
       AND (SELECT COUNT(*) FROM dbo.jogo WHERE id_jornada = @id_jornada) < dbo.udf_MaxJogosJornada()
       AND NOT EXISTS (
            SELECT 1
            FROM dbo.jogo AS jg
            INNER JOIN dbo.participa_jogo AS pj ON pj.id_jogo = jg.id_jogo
            WHERE jg.id_jornada = @id_jornada
       )
        SET @aberta = 1;

    RETURN @aberta;
END;
GO

-- Id da jornada atual: a primeira (por numero) que nao esta concluida.
-- Concluida = 9 jogos e todos com resultados. Devolve NULL se todas estiverem concluidas.
IF OBJECT_ID('dbo.udf_JornadaAtual', 'FN') IS NOT NULL DROP FUNCTION dbo.udf_JornadaAtual;
GO

CREATE FUNCTION dbo.udf_JornadaAtual()
RETURNS INT
AS
BEGIN
    DECLARE @id_jornada INT;

    SELECT TOP 1 @id_jornada = jo.id_jornada
    FROM dbo.jornada AS jo
    WHERE (SELECT COUNT(*) FROM dbo.jogo AS jg WHERE jg.id_jornada = jo.id_jornada) < dbo.udf_MaxJogosJornada()
       OR EXISTS (
            SELECT 1
            FROM dbo.jogo AS jg
            WHERE jg.id_jornada = jo.id_jornada
              AND NOT EXISTS (SELECT 1 FROM dbo.participa_jogo AS pj WHERE pj.id_jogo = jg.id_jogo)
       )
    ORDER BY jo.numero_jornada;

    RETURN @id_jornada;
END;
GO

-- 1 se as alteracoes taticas (e_titular, e_capitao) estao bloqueadas:
--   * nao existe jornada atual (todas concluidas), ou
--   * a jornada atual ja tem resultados registados (participa_jogo).
-- Quando o admin cria uma nova jornada (sem resultados) passa a 0 automaticamente.
IF OBJECT_ID('dbo.udf_TaticaBloqueada', 'FN') IS NOT NULL DROP FUNCTION dbo.udf_TaticaBloqueada;
GO

CREATE FUNCTION dbo.udf_TaticaBloqueada()
RETURNS BIT
AS
BEGIN
    DECLARE @bloqueada BIT = 1;
    DECLARE @id_jornada INT = dbo.udf_JornadaAtual();

    IF @id_jornada IS NOT NULL
       AND NOT EXISTS (
            SELECT 1
            FROM dbo.jogo AS jg
            INNER JOIN dbo.participa_jogo AS pj ON pj.id_jogo = jg.id_jogo
            WHERE jg.id_jornada = @id_jornada
       )
        SET @bloqueada = 0;

    RETURN @bloqueada;
END;
GO

-- ============================================================================
-- 2. UDFs INLINE TABLE-VALUED (RETURNS TABLE AS RETURN)
-- ============================================================================

-- Pontos de TODOS os plantéis numa jornada: titulares, capitao x2.
-- Usada pelos triggers (CROSS APPLY por jornada afetada).
IF OBJECT_ID('dbo.udf_PontosPlantelJornada', 'IF') IS NOT NULL DROP FUNCTION dbo.udf_PontosPlantelJornada;
GO

CREATE FUNCTION dbo.udf_PontosPlantelJornada (@id_jornada INT)
RETURNS TABLE
AS
RETURN (
    SELECT
        p.id_plantel,
        @id_jornada AS id_jornada,
        CAST(ISNULL(SUM(
            dbo.udf_CalcularPontosJogadorJogo(
                pj.golos, pj.assistencias, pj.remates_falhados, pj.exclusoes_2min,
                pj.cartoes_vermelhos, pj.cartoes_azuis, pj.defesas_gr, pj.hpi)
            * CASE WHEN s.e_capitao = 1 THEN 2.0 ELSE 1.0 END
        ), 0.0) AS DECIMAL(10,2)) AS pontos
    FROM dbo.plantel AS p
    LEFT JOIN dbo.seleciona AS s
        ON s.id_plantel = p.id_plantel AND s.e_titular = 1
    LEFT JOIN dbo.participa_jogo AS pj
        ON pj.id_jogador = s.id_jogador
       AND pj.id_jogo IN (SELECT jg.id_jogo FROM dbo.jogo AS jg WHERE jg.id_jornada = @id_jornada)
    GROUP BY p.id_plantel
);
GO

-- Classificacao de uma liga ate uma jornada (inclusive).
--   pontos_jornada = pontos nessa jornada; pontos_totais = acumulado ate essa jornada.
--   @id_jornada = NULL -> classificacao geral (total de todas as jornadas; pontos_jornada = ultima).
-- A posicao e dada pela ordenacao da consulta (a app mostra loop.index):
-- Uso:  SELECT * FROM dbo.udf_ClassificacaoLigaJornada(1, 3) ORDER BY pontos_totais DESC;
--       SELECT * FROM dbo.udf_ClassificacaoLigaJornada(1, DEFAULT) ORDER BY pontos_totais DESC;
IF OBJECT_ID('dbo.udf_ClassificacaoLigaJornada', 'IF') IS NOT NULL DROP FUNCTION dbo.udf_ClassificacaoLigaJornada;
GO

CREATE FUNCTION dbo.udf_ClassificacaoLigaJornada (
    @id_liga    INT,
    @id_jornada INT = NULL
)
RETURNS TABLE
AS
RETURN (
    SELECT
        p.id_plantel,
        p.id_utilizador,
        u.username,
        p.nome_plantel,
        ISNULL(sel.pontos_jornada, 0.0) AS pontos_jornada,
        ISNULL(tot.pontos_totais, 0.0)  AS pontos_totais
    FROM dbo.participa_liga AS pl
    INNER JOIN dbo.plantel    AS p ON p.id_plantel = pl.id_plantel
    INNER JOIN dbo.utilizador AS u ON u.id_utilizador = p.id_utilizador
    LEFT JOIN (
        SELECT pjo.id_plantel, SUM(pjo.pontos_jornada) AS pontos_totais
        FROM dbo.participa_jornada AS pjo
        INNER JOIN dbo.jornada AS jo ON jo.id_jornada = pjo.id_jornada
        WHERE @id_jornada IS NULL
           OR jo.numero_jornada <= (SELECT numero_jornada FROM dbo.jornada WHERE id_jornada = @id_jornada)
        GROUP BY pjo.id_plantel
    ) AS tot ON tot.id_plantel = p.id_plantel
    LEFT JOIN dbo.participa_jornada AS sel
        ON sel.id_plantel = p.id_plantel
       AND sel.id_jornada = ISNULL(@id_jornada, (SELECT TOP 1 id_jornada FROM dbo.jornada ORDER BY numero_jornada DESC))
    WHERE pl.id_liga = @id_liga
);
GO

-- Jogadores de um plantel com os dados que plantel.html mostra
IF OBJECT_ID('dbo.udf_JogadoresPlantel', 'IF') IS NOT NULL DROP FUNCTION dbo.udf_JogadoresPlantel;
GO

CREATE FUNCTION dbo.udf_JogadoresPlantel (@id_plantel INT)
RETURNS TABLE
AS
RETURN (
    SELECT
        j.id_jogador,
        pe.primeiro_nome,
        pe.apelido,
        j.nome_pais,
        j.altura,
        j.peso,
        j.valor_mercado,
        j.id_clube,
        c.nome  AS clube_nome,
        j.id_posicao,
        po.nome  AS posicao_nome,
        po.sigla AS posicao_sigla,
        s.preco_compra,
        s.e_titular,
        s.e_capitao,
        ISNULL(st.total_golos, 0)  AS total_golos,
        ISNULL(st.total_pontos, 0) AS total_pontos
    FROM dbo.seleciona AS s
    INNER JOIN dbo.jogador AS j  ON j.id_jogador  = s.id_jogador
    INNER JOIN dbo.pessoa  AS pe ON pe.id_pessoa  = j.id_jogador
    INNER JOIN dbo.clube   AS c  ON c.id_clube    = j.id_clube
    INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
    LEFT JOIN (
        SELECT pj.id_jogador,
               SUM(pj.golos) AS total_golos,
               SUM(dbo.udf_CalcularPontosJogadorJogo(
                       pj.golos, pj.assistencias, pj.remates_falhados, pj.exclusoes_2min,
                       pj.cartoes_vermelhos, pj.cartoes_azuis, pj.defesas_gr, pj.hpi)) AS total_pontos
        FROM dbo.participa_jogo AS pj
        GROUP BY pj.id_jogador
    ) AS st ON st.id_jogador = j.id_jogador
    WHERE s.id_plantel = @id_plantel
);
GO

-- ============================================================================
-- 3. STORED PROCEDURES (transacionais)
--    Padrao: SET NOCOUNT ON; BEGIN TRY / BEGIN TRAN / COMMIT TRAN; no CATCH faz-se
--    ROLLBACK e repoe-se a mensagem original com RAISERROR (a app mostra-a ao utilizador).
--    Os triggers de 03_triggers.sql repetem as regras: um INSERT direto nao as contorna.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 3.1 Registar utilizador + plantel (1:1) + inscricao na liga publica principal
-- ---------------------------------------------------------------------------
IF OBJECT_ID('dbo.pr_RegistarUtilizador', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_RegistarUtilizador;
GO

CREATE PROCEDURE dbo.pr_RegistarUtilizador
    @username       VARCHAR(50),
    @email          VARCHAR(100),
    @password_hash  VARCHAR(255),
    @nome_plantel   VARCHAR(100),
    @id_utilizador  INT OUTPUT,
    @id_plantel     INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF ISNULL(LTRIM(RTRIM(@username)), '') = '' OR ISNULL(LTRIM(RTRIM(@email)), '') = ''
           OR ISNULL(@password_hash, '') = '' OR ISNULL(LTRIM(RTRIM(@nome_plantel)), '') = ''
            RAISERROR('Todos os campos são obrigatórios.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.utilizador WHERE username = @username)
            RAISERROR('Esse username já está registado.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.utilizador WHERE email = @email)
            RAISERROR('Esse email já se encontra em uso.', 16, 1);

        INSERT INTO dbo.utilizador (username, email, password_hash)
        VALUES (@username, @email, @password_hash);
        SET @id_utilizador = SCOPE_IDENTITY();

        INSERT INTO dbo.plantel (nome_plantel, id_utilizador)
        VALUES (@nome_plantel, @id_utilizador);
        SET @id_plantel = SCOPE_IDENTITY();

        DECLARE @id_liga_publica INT = (SELECT TOP 1 id_liga FROM dbo.liga WHERE e_privada = 0 ORDER BY id_liga);

        IF @id_liga_publica IS NOT NULL
            INSERT INTO dbo.participa_liga (id_plantel, id_liga)
            VALUES (@id_plantel, @id_liga_publica);

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        SET @id_utilizador = NULL;
        SET @id_plantel = NULL;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- ---------------------------------------------------------------------------
-- 3.2 Criar jornada (calendario global). Nao pedida no enunciado, mas sem ela a
--     app nao consegue criar jornadas novas (todas as do seed estao completas).
-- ---------------------------------------------------------------------------
IF OBJECT_ID('dbo.pr_CriarJornada', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_CriarJornada;
GO

CREATE PROCEDURE dbo.pr_CriarJornada
    @numero_jornada INT,
    @data_inicio    DATE,
    @data_fim       DATE,
    @id_jornada     INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF @numero_jornada IS NULL OR @numero_jornada <= 0 OR @data_inicio IS NULL OR @data_fim IS NULL
            RAISERROR('Número de jornada e datas são obrigatórios.', 16, 1);

        IF @data_fim < @data_inicio
            RAISERROR('A data de fim não pode ser anterior à data de início.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.jornada WHERE numero_jornada = @numero_jornada)
            RAISERROR('Já existe uma jornada com esse número.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.jornada WHERE data_inicio <= @data_fim AND data_fim >= @data_inicio)
            RAISERROR('O intervalo de datas sobrepõe-se a outra jornada.', 16, 1);

        INSERT INTO dbo.jornada (numero_jornada, data_inicio, data_fim)
        VALUES (@numero_jornada, @data_inicio, @data_fim);
        SET @id_jornada = SCOPE_IDENTITY();

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        SET @id_jornada = NULL;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- ---------------------------------------------------------------------------
-- 3.3 Agendar jogo: insere o jogo e os 2 arbitros na mesma transacao
--     (o pavilhao nao se escolhe: resulta de clube_casa.id_pavilhao)
-- ---------------------------------------------------------------------------
IF OBJECT_ID('dbo.pr_AgendarJogo', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_AgendarJogo;
GO

CREATE PROCEDURE dbo.pr_AgendarJogo
    @id_jornada     INT,
    @data_hora      DATETIME,
    @id_clube_casa  INT,
    @id_clube_fora  INT,
    @id_arbitro1    INT,
    @id_arbitro2    INT,
    @id_jogo        INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF @id_clube_casa = @id_clube_fora
            RAISERROR('A equipa da casa e a equipa visitante não podem ser o mesmo clube.', 16, 1);

        IF @id_arbitro1 IS NULL OR @id_arbitro2 IS NULL OR @id_arbitro1 = @id_arbitro2
            RAISERROR('Têm de ser indicados 2 árbitros distintos.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.jornada WHERE id_jornada = @id_jornada)
            RAISERROR('Jornada inexistente.', 16, 1);

        IF (SELECT COUNT(*) FROM dbo.jogo WHERE id_jornada = @id_jornada) >= dbo.udf_MaxJogosJornada()
            RAISERROR('A jornada já tem o máximo de 9 jogos.', 16, 1);

        IF dbo.udf_JornadaAberta(@id_jornada) = 0
            RAISERROR('A jornada já tem resultados registados e não aceita novos jogos.', 16, 1);

        INSERT INTO dbo.jogo (data_hora, id_clube_casa, id_clube_fora, id_jornada)
        VALUES (@data_hora, @id_clube_casa, @id_clube_fora, @id_jornada);
        SET @id_jogo = SCOPE_IDENTITY();

        INSERT INTO dbo.apita (id_arbitro, id_jogo)
        VALUES (@id_arbitro1, @id_jogo), (@id_arbitro2, @id_jogo);

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        SET @id_jogo = NULL;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- ---------------------------------------------------------------------------
-- 3.4 Registar (inserir ou atualizar) a estatistica de um jogador num jogo
--     Os pontos e o resultado sao derivados; o trigger de participa_jogo recalcula
--     participa_jornada da jornada do jogo.
-- ---------------------------------------------------------------------------
IF OBJECT_ID('dbo.pr_RegistarEstatisticaJogo', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_RegistarEstatisticaJogo;
GO

CREATE PROCEDURE dbo.pr_RegistarEstatisticaJogo
    @id_jogo            INT,
    @id_jogador         INT,
    @golos              INT = 0,
    @assistencias       INT = 0,
    @remates_falhados   INT = 0,
    @exclusoes_2min     INT = 0,
    @cartoes_vermelhos  INT = 0,
    @cartoes_azuis      INT = 0,
    @defesas_gr         INT = 0,
    @hpi                DECIMAL(6,2) = 0
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF NOT EXISTS (SELECT 1 FROM dbo.jogo WHERE id_jogo = @id_jogo)
            RAISERROR('Jogo não encontrado.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.jogador WHERE id_jogador = @id_jogador)
            RAISERROR('Jogador não encontrado.', 16, 1);

        IF @golos < 0 OR @assistencias < 0 OR @remates_falhados < 0 OR @exclusoes_2min < 0
           OR @cartoes_vermelhos < 0 OR @cartoes_azuis < 0 OR @defesas_gr < 0
            RAISERROR('As estatísticas não podem ter valores negativos.', 16, 1);

        IF @cartoes_vermelhos > 1 OR @cartoes_azuis > 1
            RAISERROR('Máximo de 1 cartão vermelho e 1 cartão azul por jogador e jogo.', 16, 1);

        UPDATE dbo.participa_jogo
        SET golos = @golos,
            assistencias = @assistencias,
            remates_falhados = @remates_falhados,
            exclusoes_2min = @exclusoes_2min,
            cartoes_vermelhos = @cartoes_vermelhos,
            cartoes_azuis = @cartoes_azuis,
            defesas_gr = @defesas_gr,
            hpi = @hpi
        WHERE id_jogador = @id_jogador AND id_jogo = @id_jogo;

        IF @@ROWCOUNT = 0
            INSERT INTO dbo.participa_jogo
                (id_jogador, id_jogo, golos, assistencias, remates_falhados, exclusoes_2min,
                 cartoes_vermelhos, cartoes_azuis, defesas_gr, hpi)
            VALUES
                (@id_jogador, @id_jogo, @golos, @assistencias, @remates_falhados, @exclusoes_2min,
                 @cartoes_vermelhos, @cartoes_azuis, @defesas_gr, @hpi);

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- ---------------------------------------------------------------------------
-- 3.5 Gestao de plantel
-- ---------------------------------------------------------------------------

-- Contratar jogador (preco = valor de mercado atual, fixado em preco_compra).
-- Entra como titular se couber nos 7 e respeitando 1 GR titular; o ultimo lugar
-- de titular fica reservado ao GR enquanto ainda nao houver um. Com a tatica
-- bloqueada (udf_TaticaBloqueada) entra sempre como suplente.
IF OBJECT_ID('dbo.pr_AdicionarJogadorPlantel', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_AdicionarJogadorPlantel;
GO

CREATE PROCEDURE dbo.pr_AdicionarJogadorPlantel
    @id_plantel INT,
    @id_jogador INT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF NOT EXISTS (SELECT 1 FROM dbo.plantel WHERE id_plantel = @id_plantel)
            RAISERROR('Plantel não encontrado.', 16, 1);

        DECLARE @preco DECIMAL(12,2), @e_gr BIT;

        SELECT @preco = j.valor_mercado,
               @e_gr  = CASE WHEN po.sigla = 'GR' THEN 1 ELSE 0 END
        FROM dbo.jogador AS j
        INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
        WHERE j.id_jogador = @id_jogador;

        IF @preco IS NULL
            RAISERROR('Jogador não encontrado.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.seleciona WHERE id_plantel = @id_plantel AND id_jogador = @id_jogador)
            RAISERROR('Este jogador já se encontra no teu plantel.', 16, 1);

        DECLARE @n_jogadores INT, @n_titulares INT, @n_gr_titulares INT;

        SELECT @n_jogadores = COUNT(*),
               @n_titulares = ISNULL(SUM(CASE WHEN s.e_titular = 1 THEN 1 ELSE 0 END), 0),
               @n_gr_titulares = ISNULL(SUM(CASE WHEN s.e_titular = 1 AND po.sigla = 'GR' THEN 1 ELSE 0 END), 0)
        FROM dbo.seleciona AS s
        INNER JOIN dbo.jogador AS j  ON j.id_jogador = s.id_jogador
        INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
        WHERE s.id_plantel = @id_plantel;

        IF @n_jogadores >= 14
            RAISERROR('O plantel já atingiu o limite regulamentar de 14 jogadores.', 16, 1);

        DECLARE @restante DECIMAL(12,2) = dbo.udf_OrcamentoRestante(@id_plantel);

        IF @restante < @preco
        BEGIN
            DECLARE @msg_orc NVARCHAR(200) =
                N'Orçamento insuficiente! Necessitas de ' + CONVERT(NVARCHAR(30), @preco) +
                N' € e tens apenas ' + CONVERT(NVARCHAR(30), @restante) + N' € disponíveis.';
            RAISERROR('%s', 16, 1, @msg_orc);
        END;

        DECLARE @e_titular BIT = 0;

        IF @n_titulares < 7
        BEGIN
            IF @e_gr = 1
                SET @e_titular = CASE WHEN @n_gr_titulares = 0 THEN 1 ELSE 0 END;
            ELSE
                SET @e_titular = CASE WHEN @n_titulares < 6 OR @n_gr_titulares = 1 THEN 1 ELSE 0 END;
        END;

        -- com a tatica bloqueada (jornada em curso/concluida) contrata-se sempre para o banco
        IF dbo.udf_TaticaBloqueada() = 1
            SET @e_titular = 0;

        INSERT INTO dbo.seleciona (id_plantel, id_jogador, e_titular, e_capitao, preco_compra)
        VALUES (@id_plantel, @id_jogador, @e_titular, 0, @preco);

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- Vender jogador: o preco_compra volta ao orcamento (orcamento = inicial - soma dos preco_compra)
IF OBJECT_ID('dbo.pr_RemoverJogadorPlantel', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_RemoverJogadorPlantel;
GO

CREATE PROCEDURE dbo.pr_RemoverJogadorPlantel
    @id_plantel INT,
    @id_jogador INT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF NOT EXISTS (SELECT 1 FROM dbo.plantel WHERE id_plantel = @id_plantel)
            RAISERROR('Plantel não encontrado.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.seleciona WHERE id_plantel = @id_plantel AND id_jogador = @id_jogador)
            RAISERROR('Jogador não encontrado no plantel.', 16, 1);

        -- vender um titular durante uma jornada com resultados alteraria os pontos dessa jornada
        IF EXISTS (SELECT 1 FROM dbo.seleciona WHERE id_plantel = @id_plantel AND id_jogador = @id_jogador AND e_titular = 1)
           AND dbo.udf_TaticaBloqueada() = 1
           AND dbo.udf_JornadaAtual() IS NOT NULL
            RAISERROR('Não podes vender um titular enquanto a jornada em curso já tem resultados. Passa-o primeiro a suplente quando a jornada terminar.', 16, 1);

        DELETE FROM dbo.seleciona
        WHERE id_plantel = @id_plantel AND id_jogador = @id_jogador;

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- Alternar titular/suplente. Passar a suplente retira tambem a capitania.
IF OBJECT_ID('dbo.pr_ToggleTitular', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_ToggleTitular;
GO

CREATE PROCEDURE dbo.pr_ToggleTitular
    @id_plantel INT,
    @id_jogador INT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        DECLARE @e_titular BIT, @e_gr BIT;

        SELECT @e_titular = s.e_titular,
               @e_gr = CASE WHEN po.sigla = 'GR' THEN 1 ELSE 0 END
        FROM dbo.seleciona AS s
        INNER JOIN dbo.jogador AS j  ON j.id_jogador = s.id_jogador
        INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
        WHERE s.id_plantel = @id_plantel AND s.id_jogador = @id_jogador;

        IF @e_titular IS NULL
            RAISERROR('Jogador não encontrado no plantel.', 16, 1);

        IF dbo.udf_TaticaBloqueada() = 1
            RAISERROR('Alterações ao sete inicial bloqueadas: a jornada em curso já tem resultados ou ainda não há nova jornada aberta.', 16, 1);

        IF @e_titular = 1
        BEGIN
            UPDATE dbo.seleciona
            SET e_titular = 0, e_capitao = 0
            WHERE id_plantel = @id_plantel AND id_jogador = @id_jogador;
        END
        ELSE
        BEGIN
            DECLARE @n_titulares INT, @n_gr_titulares INT;

            SELECT @n_titulares = ISNULL(SUM(CASE WHEN s.e_titular = 1 THEN 1 ELSE 0 END), 0),
                   @n_gr_titulares = ISNULL(SUM(CASE WHEN s.e_titular = 1 AND po.sigla = 'GR' THEN 1 ELSE 0 END), 0)
            FROM dbo.seleciona AS s
            INNER JOIN dbo.jogador AS j  ON j.id_jogador = s.id_jogador
            INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
            WHERE s.id_plantel = @id_plantel;

            IF @n_titulares >= 7
                RAISERROR('Já tens 7 titulares. Passa primeiro um titular a suplente.', 16, 1);

            IF @e_gr = 1 AND @n_gr_titulares >= 1
                RAISERROR('Já tens um guarda-redes titular. Passa-o primeiro a suplente.', 16, 1);

            IF @e_gr = 0 AND @n_titulares = 6 AND @n_gr_titulares = 0
                RAISERROR('O 7.º titular tem de ser o guarda-redes. Promove primeiro um guarda-redes.', 16, 1);

            UPDATE dbo.seleciona
            SET e_titular = 1
            WHERE id_plantel = @id_plantel AND id_jogador = @id_jogador;
        END;

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- Definir capitao (@e_capitao = 1, retira a capitania aos outros) ou retira-la (@e_capitao = 0).
IF OBJECT_ID('dbo.pr_DefinirCapitao', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_DefinirCapitao;
GO

CREATE PROCEDURE dbo.pr_DefinirCapitao
    @id_plantel INT,
    @id_jogador INT,
    @e_capitao  BIT = 1
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        DECLARE @e_titular BIT;

        SELECT @e_titular = e_titular
        FROM dbo.seleciona
        WHERE id_plantel = @id_plantel AND id_jogador = @id_jogador;

        IF @e_titular IS NULL
            RAISERROR('Jogador não encontrado no plantel.', 16, 1);

        IF dbo.udf_TaticaBloqueada() = 1
            RAISERROR('Alterações ao capitão bloqueadas: a jornada em curso já tem resultados ou ainda não há nova jornada aberta.', 16, 1);

        IF @e_capitao = 1 AND @e_titular = 0
            RAISERROR('Apenas jogadores titulares podem ser capitães.', 16, 1);

        -- primeiro limpa-se a capitania do plantel, depois atribui-se (indice unico filtrado)
        UPDATE dbo.seleciona
        SET e_capitao = 0
        WHERE id_plantel = @id_plantel AND e_capitao = 1;

        IF @e_capitao = 1
            UPDATE dbo.seleciona
            SET e_capitao = 1
            WHERE id_plantel = @id_plantel AND id_jogador = @id_jogador;

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- Renomear plantel
IF OBJECT_ID('dbo.pr_RenomearPlantel', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_RenomearPlantel;
GO

CREATE PROCEDURE dbo.pr_RenomearPlantel
    @id_plantel   INT,
    @nome_plantel NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        SET @nome_plantel = LTRIM(RTRIM(@nome_plantel));

        IF NOT EXISTS (SELECT 1 FROM dbo.plantel WHERE id_plantel = @id_plantel)
            RAISERROR('Plantel não encontrado.', 16, 1);

        IF ISNULL(@nome_plantel, N'') = N'' OR LEN(@nome_plantel) > 100
            RAISERROR('Indica um nome de plantel válido (máximo 100 caracteres).', 16, 1);

        UPDATE dbo.plantel
        SET nome_plantel = @nome_plantel
        WHERE id_plantel = @id_plantel;

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- ---------------------------------------------------------------------------
-- 3.6 Gestao de ligas
-- ---------------------------------------------------------------------------

-- Criar liga e inscrever automaticamente o plantel do criador.
-- Liga publica forca codigo_acesso = NULL; liga privada exige codigo unico.
IF OBJECT_ID('dbo.pr_CriarLiga', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_CriarLiga;
GO

CREATE PROCEDURE dbo.pr_CriarLiga
    @nome           VARCHAR(100),
    @e_privada      BIT,
    @codigo_acesso  VARCHAR(50) = NULL,
    @nome_pais      VARCHAR(50) = NULL,
    @id_utilizador  INT,
    @id_liga        INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        SET @nome = LTRIM(RTRIM(@nome));
        SET @codigo_acesso = NULLIF(LTRIM(RTRIM(@codigo_acesso)), '');
        SET @nome_pais = NULLIF(LTRIM(RTRIM(@nome_pais)), '');

        IF ISNULL(@nome, '') = ''
            RAISERROR('O nome da liga é obrigatório.', 16, 1);

        IF @e_privada = 1 AND @codigo_acesso IS NULL
            RAISERROR('As ligas privadas exigem um código de acesso.', 16, 1);

        IF @e_privada = 0
            SET @codigo_acesso = NULL;

        IF @codigo_acesso IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.liga WHERE codigo_acesso = @codigo_acesso)
            RAISERROR('Esse código de acesso já está atribuído a outra liga.', 16, 1);

        IF @nome_pais IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.pais WHERE nome = @nome_pais)
            RAISERROR('País inexistente.', 16, 1);

        DECLARE @id_plantel INT = (SELECT id_plantel FROM dbo.plantel WHERE id_utilizador = @id_utilizador);

        IF @id_plantel IS NULL
            RAISERROR('O utilizador não tem plantel.', 16, 1);

        INSERT INTO dbo.liga (nome, codigo_acesso, e_privada, nome_pais, id_utilizador)
        VALUES (@nome, @codigo_acesso, @e_privada, @nome_pais, @id_utilizador);
        SET @id_liga = SCOPE_IDENTITY();

        INSERT INTO dbo.participa_liga (id_plantel, id_liga)
        VALUES (@id_plantel, @id_liga);

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        SET @id_liga = NULL;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- Inscrever plantel numa liga (liga privada exige o codigo de acesso correto)
IF OBJECT_ID('dbo.pr_InscreverLiga', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_InscreverLiga;
GO

CREATE PROCEDURE dbo.pr_InscreverLiga
    @id_plantel     INT,
    @id_liga        INT,
    @codigo_acesso  VARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        DECLARE @e_privada BIT, @codigo VARCHAR(50);

        SELECT @e_privada = e_privada, @codigo = codigo_acesso
        FROM dbo.liga
        WHERE id_liga = @id_liga;

        IF @e_privada IS NULL
            RAISERROR('Liga não encontrada.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.plantel WHERE id_plantel = @id_plantel)
            RAISERROR('Plantel não encontrado.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.participa_liga WHERE id_plantel = @id_plantel AND id_liga = @id_liga)
            RAISERROR('O teu plantel já está inscrito nesta liga.', 16, 1);

        IF @e_privada = 1 AND ISNULL(LTRIM(RTRIM(@codigo_acesso)), '') <> ISNULL(@codigo, '')
            RAISERROR('Código de acesso incorreto para esta liga privada.', 16, 1);

        INSERT INTO dbo.participa_liga (id_plantel, id_liga)
        VALUES (@id_plantel, @id_liga);

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- ---------------------------------------------------------------------------
-- 3.7 CRUD de jogadores (pessoa + jogador na mesma transacao)
-- ---------------------------------------------------------------------------
IF OBJECT_ID('dbo.pr_CriarJogador', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_CriarJogador;
GO

CREATE PROCEDURE dbo.pr_CriarJogador
    @primeiro_nome  VARCHAR(50),
    @apelido        VARCHAR(50),
    @data_nasc      DATE,
    @nome_pais      VARCHAR(50),
    @id_clube       INT,
    @id_posicao     INT,
    @altura         INT = NULL,
    @peso           DECIMAL(5,2) = NULL,
    @valor_mercado  DECIMAL(12,2) = 0,
    @id_jogador     INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF ISNULL(LTRIM(RTRIM(@primeiro_nome)), '') = '' OR ISNULL(LTRIM(RTRIM(@apelido)), '') = ''
            RAISERROR('O primeiro nome e o apelido são obrigatórios.', 16, 1);

        IF @data_nasc IS NULL OR @data_nasc > CAST(GETDATE() AS DATE)
            RAISERROR('A data de nascimento é obrigatória e não pode ser futura.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.pais WHERE nome = @nome_pais)
            RAISERROR('País inexistente.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.clube WHERE id_clube = @id_clube)
            RAISERROR('Clube inexistente.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.posicao WHERE id_posicao = @id_posicao)
            RAISERROR('Posição inexistente.', 16, 1);

        IF (@altura IS NOT NULL AND @altura <= 0) OR (@peso IS NOT NULL AND @peso <= 0) OR @valor_mercado < 0
            RAISERROR('Altura e peso têm de ser positivos e o valor de mercado não pode ser negativo.', 16, 1);

        INSERT INTO dbo.pessoa (primeiro_nome, apelido, data_nasc)
        VALUES (LTRIM(RTRIM(@primeiro_nome)), LTRIM(RTRIM(@apelido)), @data_nasc);
        SET @id_jogador = SCOPE_IDENTITY();

        INSERT INTO dbo.jogador (id_jogador, altura, peso, valor_mercado, nome_pais, id_clube, id_posicao)
        VALUES (@id_jogador, @altura, @peso, @valor_mercado, @nome_pais, @id_clube, @id_posicao);

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        SET @id_jogador = NULL;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- A mudanca de clube de um jogador com estatisticas e recusada pelo trigger
-- trg_Jogador_TransferenciaComHistorico; a mudanca de posicao de um titular e recusada aqui.
IF OBJECT_ID('dbo.pr_EditarJogador', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_EditarJogador;
GO

CREATE PROCEDURE dbo.pr_EditarJogador
    @id_jogador     INT,
    @primeiro_nome  VARCHAR(50),
    @apelido        VARCHAR(50),
    @data_nasc      DATE,
    @nome_pais      VARCHAR(50),
    @id_clube       INT,
    @id_posicao     INT,
    @altura         INT = NULL,
    @peso           DECIMAL(5,2) = NULL,
    @valor_mercado  DECIMAL(12,2) = 0
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF NOT EXISTS (SELECT 1 FROM dbo.jogador WHERE id_jogador = @id_jogador)
            RAISERROR('Jogador não encontrado.', 16, 1);

        IF ISNULL(LTRIM(RTRIM(@primeiro_nome)), '') = '' OR ISNULL(LTRIM(RTRIM(@apelido)), '') = ''
            RAISERROR('O primeiro nome e o apelido são obrigatórios.', 16, 1);

        IF @data_nasc IS NULL OR @data_nasc > CAST(GETDATE() AS DATE)
            RAISERROR('A data de nascimento é obrigatória e não pode ser futura.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.pais WHERE nome = @nome_pais)
            RAISERROR('País inexistente.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.clube WHERE id_clube = @id_clube)
            RAISERROR('Clube inexistente.', 16, 1);

        IF NOT EXISTS (SELECT 1 FROM dbo.posicao WHERE id_posicao = @id_posicao)
            RAISERROR('Posição inexistente.', 16, 1);

        IF (@altura IS NOT NULL AND @altura <= 0) OR (@peso IS NOT NULL AND @peso <= 0) OR @valor_mercado < 0
            RAISERROR('Altura e peso têm de ser positivos e o valor de mercado não pode ser negativo.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.jogador WHERE id_jogador = @id_jogador AND id_posicao <> @id_posicao)
           AND EXISTS (SELECT 1 FROM dbo.seleciona WHERE id_jogador = @id_jogador AND e_titular = 1)
            RAISERROR('Não é possível mudar a posição de um jogador que é titular num plantel.', 16, 1);

        UPDATE dbo.pessoa
        SET primeiro_nome = LTRIM(RTRIM(@primeiro_nome)),
            apelido = LTRIM(RTRIM(@apelido)),
            data_nasc = @data_nasc
        WHERE id_pessoa = @id_jogador;

        UPDATE dbo.jogador
        SET altura = @altura,
            peso = @peso,
            valor_mercado = @valor_mercado,
            nome_pais = @nome_pais,
            id_clube = @id_clube,
            id_posicao = @id_posicao
        WHERE id_jogador = @id_jogador;

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO

-- Eliminar jogador: recusado se tiver estatisticas ou estiver em algum plantel.
-- O DELETE em pessoa remove tambem o jogador (ON DELETE CASCADE).
IF OBJECT_ID('dbo.pr_EliminarJogador', 'P') IS NOT NULL DROP PROCEDURE dbo.pr_EliminarJogador;
GO

CREATE PROCEDURE dbo.pr_EliminarJogador
    @id_jogador INT
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRAN;

        IF NOT EXISTS (SELECT 1 FROM dbo.jogador WHERE id_jogador = @id_jogador)
            RAISERROR('Jogador não encontrado.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.participa_jogo WHERE id_jogador = @id_jogador)
            RAISERROR('Não é possível eliminar um jogador com estatísticas registadas em jogos.', 16, 1);

        IF EXISTS (SELECT 1 FROM dbo.seleciona WHERE id_jogador = @id_jogador)
            RAISERROR('Não é possível eliminar um jogador que está em plantéis ativos.', 16, 1);

        DELETE FROM dbo.pessoa
        WHERE id_pessoa = @id_jogador;

        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        ROLLBACK TRAN;
        DECLARE @msg NVARCHAR(2048) = ERROR_MESSAGE();
        RAISERROR('%s', 16, 1, @msg);
    END CATCH
END;
GO