-- ============================================================================
-- 03_triggers.sql  -  Triggers de integridade e recalculo (Fantasy Handball)
--
-- ORDEM DE EXECUCAO: 01_ddl -> 04_db_init -> normalizacao -> 02_sp_functions
--                    -> 03_triggers -> 05_any_other_matter
-- Pre-requisito: 02_sp_functions.sql (usa as UDFs dbo.udf_*).
-- Re-executavel: cada trigger e apagado (IF OBJECT_ID ... DROP) e recriado. Um trigger
-- por tabela e por assunto; cada CREATE esta na sua propria batch (GO).
--
-- REGRAS DE ESCRITA
--   * AFTER trigger, set-based: dispara 1 vez por instrucao (nao por linha) e trabalha
--     sobre as tabelas logicas inserted/deleted com JOIN/GROUP BY (nunca COUNT(*) = 1).
--   * Violacao: RAISERROR('mensagem', 16, 1); ROLLBACK TRAN; RETURN;
--   * IF UPDATE(coluna) evita validacoes quando a coluna relevante nao mudou.
--   * Integridade e recalculo de uma mesma tabela ficam no MESMO trigger (integridade
--     primeiro), porque a ordem entre triggers AFTER da mesma tabela nao e garantida.
--
-- JA GARANTIDO DECLARATIVAMENTE (01_ddl + normalizacao, nao repetido aqui):
--   capitao tem de ser titular (CHECK), no maximo 1 capitao por plantel (indice
--   filtrado), 2 arbitros distintos por jogo (PK de apita), clubes casa <> fora (CHECK),
--   max. 1 cartao vermelho/azul por jogador e jogo (CHECK), liga privada <=> codigo.
-- ============================================================================
USE p3g2;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- 1. seleciona: integridade do plantel + recalculo da JORNADA ATUAL
--    Bloqueio tatico (INSERT/UPDATE/DELETE): com udf_TaticaBloqueada() = 1 (sem jornada
--      atual ou jornada atual ja com resultados) nao se altera e_titular/e_capitao,
--      nao se inserem titulares/capitaes e nao se vende um titular com jornada em curso.
--    Integridade (INSERT/UPDATE): max. 14 jogadores, custo <= orcamento inicial,
--      max. 7 titulares, max. 1 GR titular, e com 7 titulares exatamente 1 GR.
--    Recalculo (INSERT/UPDATE/DELETE): so a jornada atual (udf_JornadaAtual); as
--      jornadas concluidas mantem o historico. Sem jornada atual nao ha recalculo.
-- ============================================================================
IF OBJECT_ID('dbo.trg_Seleciona_IntegridadeRecalculo', 'TR') IS NOT NULL DROP TRIGGER dbo.trg_Seleciona_IntegridadeRecalculo;
GO

CREATE TRIGGER dbo.trg_Seleciona_IntegridadeRecalculo
ON dbo.seleciona
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @afetados TABLE (id_plantel INT NOT NULL PRIMARY KEY);

    INSERT INTO @afetados (id_plantel)
    SELECT id_plantel FROM inserted
    UNION
    SELECT id_plantel FROM deleted;

    -- ---------------- BLOQUEIO TATICO ----------------
    IF dbo.udf_TaticaBloqueada() = 1
    BEGIN
        -- novos titulares/capitaes, ou mudanca de e_titular/e_capitao em linhas existentes
        IF EXISTS (
            SELECT 1
            FROM inserted AS i
            LEFT JOIN deleted AS d ON d.id_plantel = i.id_plantel AND d.id_jogador = i.id_jogador
            WHERE (d.id_plantel IS NULL AND (i.e_titular = 1 OR i.e_capitao = 1))
               OR (d.id_plantel IS NOT NULL AND (d.e_titular <> i.e_titular OR d.e_capitao <> i.e_capitao))
        )
        BEGIN
            RAISERROR('Alterações ao sete inicial e ao capitão bloqueadas: a jornada em curso já tem resultados ou ainda não há nova jornada aberta.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;

        -- vender titulares com a jornada em curso (jornada atual com resultados)
        IF dbo.udf_JornadaAtual() IS NOT NULL
           AND EXISTS (
                SELECT 1
                FROM deleted AS d
                WHERE d.e_titular = 1
                  AND NOT EXISTS (
                        SELECT 1 FROM inserted AS i
                        WHERE i.id_plantel = d.id_plantel AND i.id_jogador = d.id_jogador
                  )
           )
        BEGIN
            RAISERROR('Não é possível vender um titular enquanto a jornada em curso já tem resultados.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;
    END;

    -- ---------------- INTEGRIDADE (so quando ha linhas inseridas/atualizadas) ----------------
    IF EXISTS (SELECT 1 FROM inserted)
    BEGIN
        IF (UPDATE(id_plantel) OR UPDATE(id_jogador))
           AND EXISTS (
                SELECT 1
                FROM dbo.seleciona AS s
                WHERE s.id_plantel IN (SELECT id_plantel FROM inserted)
                GROUP BY s.id_plantel
                HAVING COUNT(*) > 14
           )
        BEGIN
            RAISERROR('O plantel não pode exceder o limite regulamentar de 14 jogadores.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;

        IF (UPDATE(id_plantel) OR UPDATE(id_jogador) OR UPDATE(preco_compra))
           AND EXISTS (
                SELECT 1
                FROM dbo.seleciona AS s
                WHERE s.id_plantel IN (SELECT id_plantel FROM inserted)
                GROUP BY s.id_plantel
                HAVING SUM(s.preco_compra) > dbo.udf_OrcamentoInicial()
           )
        BEGIN
            RAISERROR('O custo total do plantel excede o orçamento de 100.000.000,00 €.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;

        IF UPDATE(id_plantel) OR UPDATE(id_jogador) OR UPDATE(e_titular)
        BEGIN
            IF EXISTS (
                SELECT 1
                FROM dbo.seleciona AS s
                WHERE s.id_plantel IN (SELECT id_plantel FROM inserted)
                  AND s.e_titular = 1
                GROUP BY s.id_plantel
                HAVING COUNT(*) > 7
            )
            BEGIN
                RAISERROR('O plantel não pode ter mais de 7 jogadores titulares.', 16, 1);
                ROLLBACK TRAN;
                RETURN;
            END;

            IF EXISTS (
                SELECT 1
                FROM dbo.seleciona AS s
                INNER JOIN dbo.jogador AS j  ON j.id_jogador = s.id_jogador
                INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
                WHERE s.id_plantel IN (SELECT id_plantel FROM inserted)
                  AND s.e_titular = 1
                  AND po.sigla = 'GR'
                GROUP BY s.id_plantel
                HAVING COUNT(*) > 1
            )
            BEGIN
                RAISERROR('O plantel só pode ter 1 guarda-redes titular.', 16, 1);
                ROLLBACK TRAN;
                RETURN;
            END;

            IF EXISTS (
                SELECT 1
                FROM dbo.seleciona AS s
                INNER JOIN dbo.jogador AS j  ON j.id_jogador = s.id_jogador
                INNER JOIN dbo.posicao AS po ON po.id_posicao = j.id_posicao
                WHERE s.id_plantel IN (SELECT id_plantel FROM inserted)
                  AND s.e_titular = 1
                GROUP BY s.id_plantel
                HAVING COUNT(*) = 7
                   AND SUM(CASE WHEN po.sigla = 'GR' THEN 1 ELSE 0 END) <> 1
            )
            BEGIN
                RAISERROR('Com 7 titulares, exatamente 1 tem de ser guarda-redes.', 16, 1);
                ROLLBACK TRAN;
                RETURN;
            END;
        END;
    END;

    -- ---------------- RECALCULO: apenas a jornada atual ----------------
    DECLARE @atual INT = dbo.udf_JornadaAtual();

    IF @atual IS NOT NULL
    BEGIN
        UPDATE pjor
        SET pjor.pontos_jornada = x.pontos
        FROM dbo.participa_jornada AS pjor
        INNER JOIN dbo.udf_PontosPlantelJornada(@atual) AS x ON x.id_plantel = pjor.id_plantel
        WHERE pjor.id_jornada = @atual
          AND pjor.id_plantel IN (SELECT id_plantel FROM @afetados);

        INSERT INTO dbo.participa_jornada (id_plantel, id_jornada, pontos_jornada)
        SELECT x.id_plantel, @atual, x.pontos
        FROM dbo.udf_PontosPlantelJornada(@atual) AS x
        WHERE x.id_plantel IN (SELECT id_plantel FROM @afetados)
          AND NOT EXISTS (
                SELECT 1 FROM dbo.participa_jornada AS pjor
                WHERE pjor.id_plantel = x.id_plantel AND pjor.id_jornada = @atual
          );
    END;
END;
GO

-- ============================================================================
-- 2. participa_jogo: coerencia das estatisticas + recalculo da jornada do jogo
--    Integridade (INSERT/UPDATE): o jogador pertence a um dos 2 clubes do jogo e o
--      jogo ja tem os 2 arbitros em apita.
--    Recalculo (INSERT/UPDATE/DELETE): participa_jornada apenas das jornadas dos
--      jogos alterados (titulares, capitao x2, usando o plantel atual).
-- ============================================================================
IF OBJECT_ID('dbo.trg_ParticipaJogo_IntegridadeRecalculo', 'TR') IS NOT NULL DROP TRIGGER dbo.trg_ParticipaJogo_IntegridadeRecalculo;
GO

CREATE TRIGGER dbo.trg_ParticipaJogo_IntegridadeRecalculo
ON dbo.participa_jogo
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (SELECT 1 FROM inserted)
    BEGIN
        IF (UPDATE(id_jogador) OR UPDATE(id_jogo))
           AND EXISTS (
                SELECT 1
                FROM inserted AS i
                INNER JOIN dbo.jogador AS j ON j.id_jogador = i.id_jogador
                INNER JOIN dbo.jogo    AS g ON g.id_jogo    = i.id_jogo
                WHERE j.id_clube NOT IN (g.id_clube_casa, g.id_clube_fora)
           )
        BEGIN
            RAISERROR('O jogador não pertence a nenhum dos clubes que disputam este jogo.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;

        IF UPDATE(id_jogo)
           AND EXISTS (
                SELECT 1
                FROM inserted AS i
                WHERE (SELECT COUNT(*) FROM dbo.apita AS a WHERE a.id_jogo = i.id_jogo) < 2
           )
        BEGIN
            RAISERROR('O jogo ainda não tem os 2 árbitros atribuídos: não é possível registar estatísticas.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;
    END;

    -- jornadas dos jogos inseridos, alterados ou removidos
    DECLARE @jornadas TABLE (id_jornada INT NOT NULL PRIMARY KEY);

    INSERT INTO @jornadas (id_jornada)
    SELECT DISTINCT jg.id_jornada
    FROM (SELECT id_jogo FROM inserted UNION SELECT id_jogo FROM deleted) AS a
    INNER JOIN dbo.jogo AS jg ON jg.id_jogo = a.id_jogo;

    UPDATE pjor
    SET pjor.pontos_jornada = x.pontos
    FROM @jornadas AS a
    CROSS APPLY dbo.udf_PontosPlantelJornada(a.id_jornada) AS x
    INNER JOIN dbo.participa_jornada AS pjor
        ON pjor.id_plantel = x.id_plantel AND pjor.id_jornada = a.id_jornada;

    INSERT INTO dbo.participa_jornada (id_plantel, id_jornada, pontos_jornada)
    SELECT x.id_plantel, a.id_jornada, x.pontos
    FROM @jornadas AS a
    CROSS APPLY dbo.udf_PontosPlantelJornada(a.id_jornada) AS x
    WHERE NOT EXISTS (
            SELECT 1 FROM dbo.participa_jornada AS pjor
            WHERE pjor.id_plantel = x.id_plantel AND pjor.id_jornada = a.id_jornada
    );
END;
GO

-- ============================================================================
-- 3. apita: no maximo 2 arbitros por jogo; um jogo com estatisticas nao pode
--    ficar com menos de 2. ("Exatamente 2" so e verificavel ao registar
--    estatisticas, no trigger de participa_jogo, porque o 1.o arbitro inserido
--    deixa sempre o jogo temporariamente com 1; pr_AgendarJogo insere os 2 juntos.)
-- ============================================================================
IF OBJECT_ID('dbo.trg_Apita_Integridade', 'TR') IS NOT NULL DROP TRIGGER dbo.trg_Apita_Integridade;
GO

CREATE TRIGGER dbo.trg_Apita_Integridade
ON dbo.apita
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (SELECT 1 FROM inserted)
       AND EXISTS (
            SELECT 1
            FROM dbo.apita AS a
            WHERE a.id_jogo IN (SELECT id_jogo FROM inserted)
            GROUP BY a.id_jogo
            HAVING COUNT(*) > 2
       )
    BEGIN
        RAISERROR('Um jogo não pode ter mais de 2 árbitros.', 16, 1);
        ROLLBACK TRAN;
        RETURN;
    END;

    IF EXISTS (SELECT 1 FROM deleted)
       AND EXISTS (
            SELECT 1
            FROM (SELECT DISTINCT id_jogo FROM deleted) AS d
            WHERE EXISTS (SELECT 1 FROM dbo.participa_jogo AS pj WHERE pj.id_jogo = d.id_jogo)
              AND (SELECT COUNT(*) FROM dbo.apita AS a WHERE a.id_jogo = d.id_jogo) < 2
       )
    BEGIN
        RAISERROR('Um jogo com estatísticas registadas tem de manter os 2 árbitros.', 16, 1);
        ROLLBACK TRAN;
        RETURN;
    END;
END;
GO

-- ============================================================================
-- 4. jogo: integridade do calendario
--    * nao agenda em jornada com resultados (concluida/em curso)
--    * data_hora dentro de [data_inicio, data_fim] da jornada
--    * no maximo 9 jogos por jornada
--    * no maximo 1 jogo por clube na mesma jornada
--    * confrontos unicos na epoca: cada par (casa, fora) so aparece 1 vez
--    * um jogo com estatisticas nao pode mudar de clubes nem de jornada
-- ============================================================================
IF OBJECT_ID('dbo.trg_Jogo_Calendario', 'TR') IS NOT NULL DROP TRIGGER dbo.trg_Jogo_Calendario;
GO

CREATE TRIGGER dbo.trg_Jogo_Calendario
ON dbo.jogo
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    -- 1. jogo com estatisticas e imutavel (clubes e jornada)
    IF (UPDATE(id_clube_casa) OR UPDATE(id_clube_fora) OR UPDATE(id_jornada))
       AND EXISTS (
            SELECT 1
            FROM inserted AS i
            INNER JOIN deleted AS d ON d.id_jogo = i.id_jogo
            WHERE (d.id_clube_casa <> i.id_clube_casa OR d.id_clube_fora <> i.id_clube_fora OR d.id_jornada <> i.id_jornada)
              AND EXISTS (SELECT 1 FROM dbo.participa_jogo AS pj WHERE pj.id_jogo = i.id_jogo)
       )
    BEGIN
        RAISERROR('Um jogo com estatísticas registadas não pode mudar de clubes nem de jornada.', 16, 1);
        ROLLBACK TRAN;
        RETURN;
    END;

    -- 2. nao agendar (nem mover jogos para) jornadas que ja tem resultados
    IF UPDATE(id_jornada)
       AND EXISTS (
            SELECT 1
            FROM inserted AS i
            LEFT JOIN deleted AS d ON d.id_jogo = i.id_jogo
            WHERE (d.id_jogo IS NULL OR d.id_jornada <> i.id_jornada)
              AND EXISTS (
                    SELECT 1
                    FROM dbo.jogo AS g
                    INNER JOIN dbo.participa_jogo AS pj ON pj.id_jogo = g.id_jogo
                    WHERE g.id_jornada = i.id_jornada
              )
       )
    BEGIN
        RAISERROR('A jornada já tem resultados registados: não é possível agendar mais jogos.', 16, 1);
        ROLLBACK TRAN;
        RETURN;
    END;

    -- 3. data_hora dentro da janela da jornada
    IF (UPDATE(data_hora) OR UPDATE(id_jornada))
       AND EXISTS (
            SELECT 1
            FROM inserted AS i
            INNER JOIN dbo.jornada AS jo ON jo.id_jornada = i.id_jornada
            WHERE CAST(i.data_hora AS DATE) NOT BETWEEN jo.data_inicio AND jo.data_fim
       )
    BEGIN
        RAISERROR('A data do jogo tem de estar dentro do intervalo de datas da jornada.', 16, 1);
        ROLLBACK TRAN;
        RETURN;
    END;

    IF UPDATE(id_jornada) OR UPDATE(id_clube_casa) OR UPDATE(id_clube_fora)
    BEGIN
        -- 4. no maximo 9 jogos por jornada
        IF EXISTS (
            SELECT 1
            FROM dbo.jogo AS g
            WHERE g.id_jornada IN (SELECT id_jornada FROM inserted)
            GROUP BY g.id_jornada
            HAVING COUNT(*) > dbo.udf_MaxJogosJornada()
        )
        BEGIN
            RAISERROR('Uma jornada não pode ter mais de 9 jogos.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;

        -- 5. no maximo 1 jogo por clube na mesma jornada (casa ou fora)
        IF EXISTS (
            SELECT 1
            FROM (
                SELECT g.id_jornada, g.id_clube_casa AS id_clube
                FROM dbo.jogo AS g
                WHERE g.id_jornada IN (SELECT id_jornada FROM inserted)
                UNION ALL
                SELECT g.id_jornada, g.id_clube_fora
                FROM dbo.jogo AS g
                WHERE g.id_jornada IN (SELECT id_jornada FROM inserted)
            ) AS t
            GROUP BY t.id_jornada, t.id_clube
            HAVING COUNT(*) > 1
        )
        BEGIN
            RAISERROR('Um clube não pode jogar mais do que uma vez na mesma jornada.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;

        -- 6. confrontos unicos na epoca: o par (casa, fora) so pode existir uma vez
        IF EXISTS (
            SELECT 1
            FROM dbo.jogo AS g
            INNER JOIN inserted AS i
                ON i.id_clube_casa = g.id_clube_casa AND i.id_clube_fora = g.id_clube_fora
            GROUP BY g.id_clube_casa, g.id_clube_fora
            HAVING COUNT(*) > 1
        )
        BEGIN
            RAISERROR('Este confronto (casa vs fora) já existe na época.', 16, 1);
            ROLLBACK TRAN;
            RETURN;
        END;
    END;
END;
GO

-- ============================================================================
-- 5. jogador: transferencia com historico
--    Os golos de cada clube num jogo resultam do clube ATUAL de cada jogador;
--    mudar o clube de quem ja tem estatisticas reescreveria resultados antigos.
-- ============================================================================
IF OBJECT_ID('dbo.trg_Jogador_TransferenciaComHistorico', 'TR') IS NOT NULL DROP TRIGGER dbo.trg_Jogador_TransferenciaComHistorico;
GO

CREATE TRIGGER dbo.trg_Jogador_TransferenciaComHistorico
ON dbo.jogador
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF UPDATE(id_clube)
       AND EXISTS (
            SELECT 1
            FROM inserted AS i
            INNER JOIN deleted AS d ON d.id_jogador = i.id_jogador
            WHERE d.id_clube <> i.id_clube
              AND EXISTS (SELECT 1 FROM dbo.participa_jogo AS pj WHERE pj.id_jogador = i.id_jogador)
       )
    BEGIN
        RAISERROR('Não é possível mudar o clube de um jogador com estatísticas registadas (alteraria resultados de jogos passados).', 16, 1);
        ROLLBACK TRAN;
        RETURN;
    END;
END;
GO