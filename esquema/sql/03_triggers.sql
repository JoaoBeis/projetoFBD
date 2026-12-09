USE p3g2;
GO

-- necessario para indices filtrados em seleciona e liga
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- trigger set-based: valida bloqueio tatico, limites do plantel e recalcula apenas a jornada atual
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

    IF dbo.udf_TaticaBloqueada() = 1
    BEGIN
        -- impede novos titulares/capitaes ou alteracao dos existentes com tatica bloqueada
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

        -- impede venda de titulares durante jornada em curso com resultados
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

    -- valida limites do plantel (max 14 jogadores, max 7 titulares, max 1 guarda-redes titular, max custo total)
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

    -- recalculo apenas da jornada atual (mantem historico das concluidas)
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

-- valida clube do jogador, exigencia de 2 arbitros no jogo e recalcula jornadas afetadas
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

-- maximo 2 arbitros por jogo; jogos com estatisticas nao podem ficar com menos de 2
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

-- valida o calendário dos jogos
IF OBJECT_ID('dbo.trg_Jogo_Calendario', 'TR') IS NOT NULL DROP TRIGGER dbo.trg_Jogo_Calendario;
GO

CREATE TRIGGER dbo.trg_Jogo_Calendario
ON dbo.jogo
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    -- jogos com estatisticas nao mudam de clubes nem de jornada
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

    -- impede agendar ou mover jogos para jornadas com resultados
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

    -- data_hora dentro do intervalo da jornada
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
        -- maximo 9 jogos por jornada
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

        -- maximo 1 jogo por clube na mesma jornada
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

        -- confrontos unicos na epoca (par casa/fora)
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

-- impede mudar clube de jogador com estatisticas para nao alterar resultados passados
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