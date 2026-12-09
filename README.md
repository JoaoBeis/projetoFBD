# Fantasy Handball — Trabalho Prático de FBD (Grupo P3G2)

**Elementos do Grupo:**
* João Reis, MEC: 132982 (Esforço: 50%)
* Rúben Marques, MEC: 133155 (Esforço: 50%)

---

## 1. Configuração da Base de Dados (Alteração de Utilizador)

Toda a configuração de ligação ao Microsoft SQL Server encontra-se centralizada no ficheiro:
* **`app/conf.ini`** (secção `[database]`)

Para testar a aplicação com outro utilizador da base de dados, altere os campos `username` e `password` (bem como `server` e `name`, caso necessário) em `app/conf.ini`:

```ini
[database]
server = 192.168.182.10
name = p3g2
username = <utilizador_bd>
password = <password_bd>
driver = ODBC Driver 17 for SQL Server
```

---

## 2. Replicação da Base de Dados (Scripts SQL)

Para recriar e povoar a base de dados do zero no SQL Server, execute os ficheiros da pasta `esquema/sql/` pela seguinte ordem:

1. `esquema/sql/01_ddl.sql` — Criação das tabelas base e restrições iniciais.
2. `esquema/sql/04_db_init.sql` — Povoamento inicial de dados.
3. `esquema/sql/normalizacao.sql` — Aplicação da normalização até à 3FN e restrições de integridade adicionais.
4. `esquema/sql/02_sp_functions.sql` — Criação das User-Defined Functions (`dbo.udf_*`) e Stored Procedures (`dbo.pr_*`).
5. `esquema/sql/03_triggers.sql` — Criação dos Triggers AFTER (`dbo.trg_*`).
6. `esquema/sql/05_any_other_matter.sql` — Criação das Views (`dbo.vw_*`) e Índices Non-Clustered (`IX_*`).

---

## 3. Instalação e Execução da Aplicação Web

1. Aceda à pasta `app/` e instale as dependências Python:
   ```bash
   cd app
   pip install -r requirements.txt
   ```
2. Confirme que o **ODBC Driver 17 for SQL Server** (ou o driver configurado em `app/conf.ini`) está instalado no sistema.
3. Inicie a aplicação Flask:
   ```bash
   python app.py
   ```
4. Abra no navegador o endereço indicado no terminal (por omissão `http://127.0.0.1:5000`).

> **Nota (Perfil de Administrador):** Para testar funcionalidades administrativas (criação de jornadas, agendamento de jogos, registo de estatísticas e gestão de jogadores), registe uma conta na aplicação e acrescente o respetivo `username` à lista `admins` na secção `[app]` de `app/conf.ini`.

---

## 4. Documentação Incluída

* **`esquema/RelatorioPrincipal.pdf`**: Análise de requisitos, DER, Esquema Relacional, DDL/DML, Normalização (3FN), Programação SQL (UDFs, Stored Procedures, Triggers), Views e Índices.
* **`esquema/RelatorioComplementar.pdf`**: Anexo obrigatório relativo à camada de interação em SQL nativo (`pyodbc`) entre a aplicação web Flask e o SQL Server.