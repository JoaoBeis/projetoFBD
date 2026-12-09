# Arquitetura da Aplicação (`app/`)

A aplicação Flask comunica diretamente com a base de dados `p3g2` em SQL Server através de `pyodbc`, delegando no SGBD todas as regras de negócio, validações e cálculos derivados.

## Estrutura da Pasta `app/`

* **`persistence/session.py`:** Gere as ligações `pyodbc` a partir de `conf.ini` (com fecho automático via `contextlib.closing`), disponibilizando *helpers* para consultas (`fetch_all`, `fetch_one`), execução de *Stored Procedures* (`execute_query`, `call_proc` com parâmetros `OUTPUT`) e extração das mensagens de erro lançadas por `RAISERROR`.
* **`persistence/repository.py`:** Camada de acesso a dados que lê das *Views* (`dbo.vw_*`) e *Inline Table-Valued Functions* (`dbo.udf_*`) e executa as *Stored Procedures* transacionais (`dbo.pr_*`).
* **`app.py`:** Controlador das rotas Flask, gestão de sessão, autenticação com verificação de *hash* (`werkzeug.security`), controlo de acesso de administrador (`@admin_required`, configurado em `[app] admins` no `conf.ini`) e apresentação de mensagens de erro (`flash`).
* **`conf.ini`:** Ficheiro de configuração incluído diretamente no projeto com os parâmetros de ligação à base de dados (`[database]`) e definições da aplicação (`[app]`).
* **`templates/` e `static/`:** Interface web responsiva com adaptação dinâmica ao estado da jornada (`udf_TaticaBloqueada`) e ao perfil do utilizador autenticado (ocultando ações administrativas a utilizadores comuns).