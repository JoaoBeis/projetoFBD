-- ============================================================================
-- 05_any_other_matter.sql  -  Views de leitura e indices (Fantasy Handball)
--
-- ORDEM DE EXECUCAO: 01_ddl -> 04_db_init -> normalizacao -> 02_sp_functions
--                    -> 03_triggers -> 05_any_other_matter
-- Pre-requisito: 02_sp_functions.sql (as views usam as UDFs dbo.udf_*).
-- Re-executavel: views apagadas (IF OBJECT_ID ... DROP) e recriadas; indices idem.
-- Cada CREATE VIEW esta na sua propria batch (GO).
--
-- REGRAS: nenhuma view le outra view (nested views proibidas) e nenhuma stored
-- procedure le views: todas consultam diretamente as tabelas base. As views servem
-- a aplicacao (app.py) com os atributos derivados ja calculados.
-- ============================================================================
USE p3g2;
GO

SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- 1. VIEWS
-- ============================================================================

-- Estatistica de cada jogador em cada jogo, com os pontos fantasy (derivados)
IF OBJECT_ID('dbo.vw_ParticipaJogoDetalhe', 'V') IS NOT NULL DROP VIEW dbo.vw_ParticipaJogoDetalhe;
GO

CREATE VIEW dbo.vw_ParticipaJogoDetalhe
AS
SELECT
    pj.id_jogador,
    CONCAT(pe.primeiro_nome, ' ', pe.apelido) AS nome,
    pj.id_jogo,
    jg.id_jornada,
    j.id_clube,
    pj.golos,
    pj.assistencias,
    pj.remates_falhados,
    pj.exclusoes_2min,
    pj.cartoes_vermelhos,
    pj.cartoes_azuis,
    pj.defesas_gr,
    pj.hpi,
    dbo.udf_CalcularPontosJogadorJogo(
        pj.golos, pj.assistencias, pj.remates_falhados, pj.exclusoes_2min,
        pj.cartoes_vermelhos, pj.cartoes_azuis, pj.defesas_gr, pj.hpi
    ) AS pontos_obtidos
FROM dbo.participa_jogo AS pj
INNER JOIN dbo.jogador AS j  ON j.id_jogador = pj.id_jogador
INNER JOIN dbo.pessoa  AS pe ON pe.id_pessoa = j.id_jogador
INNER JOIN dbo.jogo    AS jg ON jg.id_jogo   = pj.id_jogo;
GO

-- Jogo com jornada, clubes, pavilhao (via clube da casa) e resultado derivado.
-- golos_casa / golos_fora = NULL enquanto o jogo nao tem estatisticas (a app mostra "VS").
IF OBJECT_ID('dbo.vw_JogosDetalhe', 'V') IS NOT NULL DROP VIEW dbo.vw_JogosDetalhe;
GO

CREATE VIEW dbo.vw_JogosDetalhe
AS
SELECT
    jg.id_jogo,
    jg.id_jornada,
    jor.numero_jornada,
    CONCAT('Jornada ', jor.numero_jornada) AS nome_jornada,
    jg.data_hora,
    jg.id_clube_casa,
    cc.nome AS clube_casa,
    jg.id_clube_fora,
    cf.nome AS clube_fora,
    pav.id_pavilhao,
    pav.nome AS pavilhao_nome,
    pav.localidade AS pavilhao_localidade,
    pav.capacidade AS pavilhao_capacidade,
    CONCAT(pav.nome, ' (', pav.localidade, ')') AS pavilhao,
    CASE WHEN COUNT(pj.id_jogador) = 0 THEN NULL
         ELSE ISNULL(SUM(CASE WHEN jog.id_clube = jg.id_clube_casa THEN pj.golos END), 0)
    END AS golos_casa,
    CASE WHEN COUNT(pj.id_jogador) = 0 THEN NULL
         ELSE ISNULL(SUM(CASE WHEN jog.id_clube = jg.id_clube_fora THEN pj.golos END), 0)
    END AS golos_fora
FROM dbo.jogo AS jg
INNER JOIN dbo.jornada  AS jor ON jor.id_jornada  = jg.id_jornada
INNER JOIN dbo.clube    AS cc  ON cc.id_clube     = jg.id_clube_casa
INNER JOIN dbo.clube    AS cf  ON cf.id_clube     = jg.id_clube_fora
INNER JOIN dbo.pavilhao AS pav ON pav.id_pavilhao = cc.id_pavilhao
LEFT  JOIN dbo.participa_jogo AS pj  ON pj.id_jogo = jg.id_jogo
LEFT  JOIN dbo.jogador        AS jog ON jog.id_jogador = pj.id_jogador
GROUP BY
    jg.id_jogo, jg.id_jornada, jor.numero_jornada, jg.data_hora,
    jg.id_clube_casa, cc.nome, jg.id_clube_fora, cf.nome,
    pav.id_pavilhao, pav.nome, pav.localidade, pav.capacidade;
GO

-- Plantel com orcamento usado/restante (face a 100.000.000,00 EUR) e pontos acumulados
IF OBJECT_ID('dbo.vw_PlantelResumo', 'V') IS NOT NULL DROP VIEW dbo.vw_PlantelResumo;
GO

CREATE VIEW dbo.vw_PlantelResumo
AS
SELECT
    p.id_plantel,
    p.nome_plantel,
    p.id_utilizador,
    u.username,
    dbo.udf_OrcamentoInicial() AS orcamento_inicial,
    CAST(ISNULL(sel.usado, 0.00) AS DECIMAL(12,2)) AS orcamento_usado,
    CAST(dbo.udf_OrcamentoInicial() - ISNULL(sel.usado, 0.00) AS DECIMAL(12,2)) AS orcamento_restante,
    ISNULL(sel.num_jogadores, 0) AS num_jogadores,
    CAST(ISNULL(pts.total_pontos, 0.00) AS DECIMAL(10,2)) AS pontos_acumulados
FROM dbo.plantel AS p
INNER JOIN dbo.utilizador AS u ON u.id_utilizador = p.id_utilizador
LEFT JOIN (
    SELECT id_plantel, SUM(preco_compra) AS usado, COUNT(*) AS num_jogadores
    FROM dbo.seleciona
    GROUP BY id_plantel
) AS sel ON sel.id_plantel = p.id_plantel
LEFT JOIN (
    SELECT id_plantel, SUM(pontos_jornada) AS total_pontos
    FROM dbo.participa_jornada
    GROUP BY id_plantel
) AS pts ON pts.id_plantel = p.id_plantel;
GO

-- Classificacao geral de cada liga. A ordem e a posicao sao dadas pela consulta da app:
--   SELECT * FROM dbo.vw_ClassificacaoLiga WHERE id_liga = ? ORDER BY pontos_totais DESC
-- Para uma jornada especifica usar dbo.udf_ClassificacaoLigaJornada(@id_liga, @id_jornada).
IF OBJECT_ID('dbo.vw_ClassificacaoLiga', 'V') IS NOT NULL DROP VIEW dbo.vw_ClassificacaoLiga;
GO

CREATE VIEW dbo.vw_ClassificacaoLiga
AS
SELECT
    pl.id_liga,
    p.id_plantel,
    p.id_utilizador,
    u.username,
    p.nome_plantel,
    ISNULL(sel.num_jogadores, 0) AS num_jogadores,
    CAST(ISNULL(pts.total_pontos, 0.00) AS DECIMAL(10,2)) AS pontos_totais
FROM dbo.participa_liga AS pl
INNER JOIN dbo.plantel    AS p ON p.id_plantel    = pl.id_plantel
INNER JOIN dbo.utilizador AS u ON u.id_utilizador = p.id_utilizador
LEFT JOIN (
    SELECT id_plantel, COUNT(*) AS num_jogadores
    FROM dbo.seleciona
    GROUP BY id_plantel
) AS sel ON sel.id_plantel = p.id_plantel
LEFT JOIN (
    SELECT id_plantel, SUM(pontos_jornada) AS total_pontos
    FROM dbo.participa_jornada
    GROUP BY id_plantel
) AS pts ON pts.id_plantel = p.id_plantel;
GO

-- Jornadas que ainda aceitam jogos: menos de 9 agendados e sem resultados
-- (criterio unico em dbo.udf_JornadaAberta, partilhado com pr_AgendarJogo)
IF OBJECT_ID('dbo.vw_JornadasAbertas', 'V') IS NOT NULL DROP VIEW dbo.vw_JornadasAbertas;
GO

CREATE VIEW dbo.vw_JornadasAbertas
AS
SELECT
    jo.id_jornada,
    jo.numero_jornada,
    jo.data_inicio,
    jo.data_fim,
    COUNT(jg.id_jogo) AS jogos_agendados,
    dbo.udf_MaxJogosJornada() - COUNT(jg.id_jogo) AS vagas
FROM dbo.jornada AS jo
LEFT JOIN dbo.jogo AS jg ON jg.id_jornada = jo.id_jornada
WHERE dbo.udf_JornadaAberta(jo.id_jornada) = 1
GROUP BY jo.id_jornada, jo.numero_jornada, jo.data_inicio, jo.data_fim;
GO

-- ============================================================================
-- 2. INDICES NONCLUSTERED
--    As PK compostas ja indexam o 1.o atributo: participa_jogo(id_jogador, id_jogo),
--    seleciona(id_plantel, id_jogador), participa_jornada(id_plantel, id_jornada),
--    participa_liga(id_plantel, id_liga), apita(id_arbitro, id_jogo). Por isso NAO se
--    cria indice em seleciona(id_plantel) nem participa_jornada(id_plantel); os
--    indices abaixo cobrem as pesquisas pelo OUTRO atributo da chave e as FK.
--    (UNIQUE ja indexa: clube.nome, clube.id_pavilhao, treinador.id_clube, plantel.id_utilizador...)
--    O IF EXISTS (sys.indexes) antes de cada DROP INDEX torna o script re-executavel.
-- ============================================================================

-- Ficha de jogo, resultado (soma de golos) e pontos por jogo: pesquisa por id_jogo
-- (a PK comeca em id_jogador). INCLUDE cobre as colunas lidas, sem voltar a tabela.
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_ParticipaJogo_Jogo' AND object_id = OBJECT_ID('dbo.participa_jogo'))
    DROP INDEX IX_ParticipaJogo_Jogo ON dbo.participa_jogo;
CREATE NONCLUSTERED INDEX IX_ParticipaJogo_Jogo
    ON dbo.participa_jogo (id_jogo)
    INCLUDE (id_jogador, golos, assistencias, remates_falhados, exclusoes_2min,
             cartoes_vermelhos, cartoes_azuis, defesas_gr, hpi);
GO

-- Recalculo de pontos: dado um jogador, que plantéis o tem como titular/capitao
-- (a PK de seleciona comeca em id_plantel).
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_Seleciona_Jogador' AND object_id = OBJECT_ID('dbo.seleciona'))
    DROP INDEX IX_Seleciona_Jogador ON dbo.seleciona;
CREATE NONCLUSTERED INDEX IX_Seleciona_Jogador
    ON dbo.seleciona (id_jogador)
    INCLUDE (id_plantel, e_titular, e_capitao);
GO

-- Classificacao por jornada e recalculo: linhas de uma jornada
-- (a PK de participa_jornada comeca em id_plantel).
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_ParticipaJornada_Jornada' AND object_id = OBJECT_ID('dbo.participa_jornada'))
    DROP INDEX IX_ParticipaJornada_Jornada ON dbo.participa_jornada;
CREATE NONCLUSTERED INDEX IX_ParticipaJornada_Jornada
    ON dbo.participa_jornada (id_jornada)
    INCLUDE (id_plantel, pontos_jornada);
GO

-- Classificacao de uma liga: plantéis inscritos numa liga (a PK comeca em id_plantel)
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_ParticipaLiga_Liga' AND object_id = OBJECT_ID('dbo.participa_liga'))
    DROP INDEX IX_ParticipaLiga_Liga ON dbo.participa_liga;
CREATE NONCLUSTERED INDEX IX_ParticipaLiga_Liga
    ON dbo.participa_liga (id_liga);
GO

-- Calendario: jogos de uma jornada (triggers de calendario, vw_JogosDetalhe, vw_JornadasAbertas)
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_Jogo_Jornada' AND object_id = OBJECT_ID('dbo.jogo'))
    DROP INDEX IX_Jogo_Jornada ON dbo.jogo;
CREATE NONCLUSTERED INDEX IX_Jogo_Jornada
    ON dbo.jogo (id_jornada)
    INCLUDE (id_clube_casa, id_clube_fora, data_hora);
GO

-- Jogos de um clube (calendario do clube e regra "1 jogo por clube e jornada")
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_Jogo_ClubeCasa' AND object_id = OBJECT_ID('dbo.jogo'))
    DROP INDEX IX_Jogo_ClubeCasa ON dbo.jogo;
CREATE NONCLUSTERED INDEX IX_Jogo_ClubeCasa ON dbo.jogo (id_clube_casa);
GO

IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_Jogo_ClubeFora' AND object_id = OBJECT_ID('dbo.jogo'))
    DROP INDEX IX_Jogo_ClubeFora ON dbo.jogo;
CREATE NONCLUSTERED INDEX IX_Jogo_ClubeFora ON dbo.jogo (id_clube_fora);
GO

-- Arbitros de um jogo (ficha de jogo e trigger de apita): a PK comeca em id_arbitro
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_Apita_Jogo' AND object_id = OBJECT_ID('dbo.apita'))
    DROP INDEX IX_Apita_Jogo ON dbo.apita;
CREATE NONCLUSTERED INDEX IX_Apita_Jogo ON dbo.apita (id_jogo);
GO

-- Jogadores de um clube (clubes.html, mercado, filtros por clube)
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_Jogador_Clube' AND object_id = OBJECT_ID('dbo.jogador'))
    DROP INDEX IX_Jogador_Clube ON dbo.jogador;
CREATE NONCLUSTERED INDEX IX_Jogador_Clube
    ON dbo.jogador (id_clube)
    INCLUDE (id_posicao, valor_mercado);
GO

-- ============================================================================
-- 3. VERIFICACOES RAPIDAS (executar depois de correr tudo; ver valores esperados)
-- ============================================================================
-- SELECT * FROM dbo.vw_PlantelResumo ORDER BY id_plantel;          -- pontos_acumulados do seed corrigido: 558.36 / 466.14 / 366.63 / 668.94 / 0.00 (plantel 5 = admin)
-- SELECT * FROM dbo.vw_JogosDetalhe ORDER BY id_jogo;              -- 45 jogos, golos_casa/golos_fora preenchidos
-- SELECT * FROM dbo.vw_JornadasAbertas;                            -- vazia no seed (as 5 jornadas estao completas)
-- SELECT * FROM dbo.vw_ClassificacaoLiga ORDER BY id_liga, pontos_totais DESC;
-- SELECT * FROM dbo.udf_ClassificacaoLigaJornada(1, 3) ORDER BY pontos_totais DESC;
-- SELECT dbo.udf_JornadaAtual();                                   -- NULL no seed (todas concluidas)