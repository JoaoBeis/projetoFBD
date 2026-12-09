# Camada de Interação com a Base de Dados

**Unidade Curricular:** Fundamentos de Base de Dados (FBD)  
**Grupo:** P3G2  
- João Reis, MEC: 132982  
- Rúben Marques, MEC: 133155  

**Tecnologias da Camada de Apresentação:** Python 3, Flask, `pyodbc` (ODBC Driver 17 for SQL Server)

---

## 1. Arquitetura de Comunicação (Sem ORM)

Em conformidade com as regras da unidade curricular, a aplicação web não utiliza qualquer *Object-Relational Mapper* (ORM) nem executa cálculos de negócio ou validações de integridade em memória Python. Toda a comunicação com o SGBD **Microsoft SQL Server** (`192.168.182.10`, base de dados `p3g2`) é efetuada diretamente em **SQL nativo** através da biblioteca `pyodbc`, seguindo uma arquitetura em três camadas:

1. **Camada de Controlo (`app/app.py`):** Recebe os pedidos HTTP (`GET`/`POST`) das páginas web, valida a sessão do utilizador e invoca os métodos do repositório.
2. **Camada de Repositório (`app/persistence/repository.py`):** Mapeia cada ação funcional da aplicação para uma consulta a uma *View* ou *Inline Table-Valued Function* (leitura) ou para a execução de uma *Stored Procedure* transacional (escrita).
3. **Camada de Sessão (`app/persistence/session.py`):** Lê os parâmetros de ligação a partir de `conf.ini`, gere o ciclo de vida das ligações (`contextlib.closing`) com `autocommit=False` e interceta as exceções SQL lançadas pelo servidor.

---

## 2. Gestão de Ligações e Tratamento de Erros (`session.py`)

Para garantir que nenhuma ligação fica pendente no servidor e que as regras de negócio definidas nos *Triggers* e *Stored Procedures* são comunicadas ao utilizador, o módulo `session.py` implementa quatro mecanismos principais:

* **Leitura de Configuração (`app/conf.ini`):** Carrega dinamicamente o endereço do servidor (`server`), nome da base de dados (`name`), credenciais (`username` e `password`) e *driver* ODBC (`driver`) a partir da secção `[database]`, mantendo as credenciais fora do código-fonte (para testar a aplicação com outro utilizador da base de dados, basta alterar `username` e `password` em `app/conf.ini`).
* **Abertura e Fecho Determinístico (`create_connection`):** Utiliza `contextlib.closing` para assegurar o fecho imediato da ligação após cada pedido HTTP.
* **Interfaces Padronizadas de Execução:**
  * `fetch_all(query, params)` e `fetch_one(query, params)`: Executam instruções `SELECT` parametrizadas (prevenindo *SQL Injection*) e convertem os registos devolvidos pelo `pyodbc` em dicionários Python indexados pelo nome da coluna.
  * `execute_query(query, params)` e `call_proc(proc, params, outputs)`: Executam instruções DML simples ou invocam *Stored Procedures* via `EXEC dbo.<proc>`, efetuando `conn.commit()` em caso de sucesso (e revertendo automaticamente a transação não confirmada em caso de exceção).
* **Propagação de Erros do SGBD (`RAISERROR`):** Sempre que um *Trigger* ou *Stored Procedure* rejeita uma operação inválida (por exemplo, exceder o orçamento, ultrapassar 7 titulares ou alterar uma tática com a jornada bloqueada), o SQL Server lança `RAISERROR(..., 16, 1)`. O `session.py` captura a exceção `pyodbc.Error`, extrai a mensagem limpa do SQL Server (removendo prefixos técnicos do *driver* ODBC) e apresenta-a na interface através do sistema `flash` do Flask.

---

## 3. Processos de Leitura (Consultas a Views e UDFs)

Todas as operações de consulta da aplicação leem diretamente de *Views* (`dbo.vw_*`) ou *Inline Table-Valued Functions* (`dbo.udf_*`), garantindo que dados derivados (como pontuações, orçamentos restantes e resultados de jogos) são calculados exclusivamente no SQL Server:

| Funcionalidade na Aplicação | Objeto SQL Invocado | Descrição do Processo de Leitura |
| :--- | :--- | :--- |
| **Página Inicial e Calendário** | `dbo.vw_JogosDetalhe` e `dbo.vw_JornadasAbertas` | Obtém os jogos agendados, os respetivos pavilhões (resolvidos pelo clube visitado) e os golos agregados a partir de `participa_jogo`. |
| **Ficha Estatística de um Jogo** | `dbo.vw_ParticipaJogoDetalhe` | Lista o desempenho individual de cada atleta no encontro (golos, assistências, defesas, sanções, HPI) e os pontos fantasy calculados pela `udf_CalcularPontosJogadorJogo`. |
| **Gestão do Meu Plantel** | `dbo.vw_PlantelResumo` e `dbo.udf_JogadoresPlantel` | Carrega os atletas convocados pelo utilizador, estatuto de titular/suplente, capitão, valor de compra e orçamento restante (calculado com `udf_OrcamentoInicial()`, sendo `udf_OrcamentoRestante` utilizada nas validações de compra em `pr_AdicionarJogadorPlantel`). |
| **Controlo de Bloqueio Tático** | `dbo.udf_TaticaBloqueada()` e `dbo.udf_JornadaAtual()` | Verifica em tempo real se a jornada corrente já possui estatísticas registadas, bloqueando visualmente os botões de alteração tática quando o retorno é `1`. |
| **Classificação das Ligas** | `dbo.vw_ClassificacaoLiga` e `dbo.udf_ClassificacaoLigaJornada` | Calcula a pontuação acumulada de cada plantel na liga (soma de `participa_jornada.pontos_jornada`), permitindo filtrar a classificação até uma jornada específica. |

---

## 4. Processos de Escrita (Stored Procedures Transacionais e Triggers)

Nenhuma rota da aplicação executa instruções `INSERT`, `UPDATE` ou `DELETE` diretamente sobre as tabelas base. Todas as alterações passam por *Stored Procedures* transacionais (`BEGIN TRY ... BEGIN TRAN ... COMMIT TRAN`), que por sua vez disparam os *Triggers* `AFTER` responsáveis pela integridade referencial complexa e recálculo automático:

| Processo de Negócio | Stored Procedure Executada | Triggers Ativados e Efeitos na BD |
| :--- | :--- | :--- |
| **Registo de Novo Utilizador** | `dbo.pr_RegistarUtilizador` | Insere o utilizador (com *password hash* gerado por `werkzeug.security`), cria automaticamente o seu plantel (relação 1:1) e inscreve-o na liga pública global. |
| **Autenticação (Login)** | Consulta à tabela `dbo.utilizador` | Obtém o `password_hash` armazenado para validação no servidor e verifica se o `username` consta na lista `[app] admins` do `conf.ini` para atribuir sessão administrativa. |
| **Compra e Venda de Jogadores** | `dbo.pr_AdicionarJogadorPlantel` / `pr_RemoverJogadorPlantel` / `pr_RenomearPlantel` | Dispara `trg_Seleciona_IntegridadeRecalculo` na compra/venda: valida o limite máximo de 14 jogadores e o orçamento disponível ($\le 100\,000\,000\text{ €}$), registando o `preco_compra` histórico e atualizando `participa_jornada`; `pr_RenomearPlantel` valida e atualiza `plantel.nome_plantel`. |
| **Alteração de Titulares e Capitão** | `dbo.pr_ToggleTitular` / `pr_DefinirCapitao` | Dispara `trg_Seleciona_IntegridadeRecalculo`: verifica se a jornada está desbloqueada (`udf_TaticaBloqueada() = 0`), impõe o máximo de 7 titulares (exigindo 1 Guarda-Redes ao atingir 7) e garante que o capitão é titular. |
| **Criação e Adesão a Ligas** | `dbo.pr_CriarLiga` / `pr_InscreverLiga` | Cria ligas públicas ou privadas (exigindo `codigo_acesso` único nas privadas via restrição `CHECK`) e associa o plantel do utilizador em `participa_liga`. |
| **Criação de Jornada (Admin)** | `dbo.pr_CriarJornada` | Insere uma nova jornada no calendário global com datas de início e fim coerentes. |
| **Agendamento de Jogo (Admin)** | `dbo.pr_AgendarJogo` | Insere o jogo em `dbo.jogo` e associa os 2 árbitros em `dbo.apita` na mesma transação. Ativa `trg_Jogo_Calendario` (máx. 9 jogos/jornada, 1 jogo/clube/jornada, sem confrontos repetidos) e `trg_Apita_Integridade` (exatamente 2 árbitros). |
| **Registo de Estatísticas (Admin)** | `dbo.pr_RegistarEstatisticaJogo` | Insere/atualiza o registo em `dbo.participa_jogo`. Ativa `trg_ParticipaJogo_IntegridadeRecalculo`, que valida se o atleta pertence a um dos clubes do encontro e recalcula automaticamente `participa_jornada.pontos_jornada` (aplicando o multiplicador $\times 2$ ao capitão) sem alterar jornadas anteriores. |
| **Gestão de Atletas (Admin)** | `dbo.pr_CriarJogador` / `pr_EditarJogador` / `pr_EliminarJogador` | Ativa `trg_Jogador_TransferenciaComHistorico`, impedindo a alteração de clube ou eliminação de jogadores que já possuam estatísticas registadas em jogos. |

---

## 5. Controlo de Acesso e Integridade da Sessão

* **Proteção de Sessões:** A aplicação utiliza `secret_key` (definida em `[app]` no `conf.ini`) para assinar criptograficamente os *cookies* de sessão do Flask, impedindo a adulteração da identidade do utilizador no navegador.
* **Segregação de Perfis (`@admin_required`):** Como o esquema relacional foca exclusivamente o domínio desportivo e fantasy (sem poluir a tabela `utilizador` com perfis de sistema), o controlo administrativo é aplicado na camada web através da lista `admins` no `conf.ini`, restringindo as rotas de gestão de jornadas, jogos, estatísticas e jogadores apenas aos utilizadores autorizados.