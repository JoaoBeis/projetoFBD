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

> ### Contas de Teste pré-definidas (`04_db_init.sql`)
>| Perfil | Username | Email | Password |
>| :--- | :--- | :--- | :--- |
>| **Administrador** | `admin` | `admin@fantasyhandball.pt` | `admin_123` |
>| **Utilizador** | `joao_silva` | `joao.silva@gmail.com` | `joao_456` |
>| **Utilizador** | `maria_santos` | `maria.santos@outlook.pt` | `maria_789` |
>| **Utilizador** | `carlos_mendes` | `carlos.m@sapo.pt` | `carlos_012` |
>| **Utilizador** | `ana_coach` | `ana.coach@yahoo.com` | `ana_345` |

> **Nota (Perfis de Teste):** A conta **`admin`** (`admin_123`) já está configurada em `admins` no ficheiro `app/conf.ini`, dando acesso imediato às funcionalidades administrativas (criação de jornadas, agendamento de jogos, registo de estatísticas e gestão de jogadores). As restantes contas têm plantéis e históricos de jornadas pré-definidos.

> **Modelo de Simulação (`admin`):** A aplicação não possui um simulador automático de partidas a decorrer em tempo real. Para simular o funcionamento real da época desportiva, utiliza-se a conta **`admin`**, onde é possível abrir jornadas, agendar jogos e lançar ou editar manualmente as estatísticas dos atletas, desencadeando automaticamente o recálculo das pontuações e classificações na base de dados.


---

## 4. Documentação e Demonstração Incluídas

* **`esquema/RelatorioPrincipal.pdf`**: Análise de requisitos, DER, Esquema Relacional, DDL/DML, Normalização (3FN), Programação SQL (UDFs, Stored Procedures, Triggers), Views e Índices.
* **`esquema/RelatorioComplementar.pdf`**: Anexo obrigatório relativo à camada de interação em SQL nativo (`pyodbc`) entre a aplicação web Flask e o SQL Server.
* **`video.mp4`**: Vídeo de demonstração com o percurso funcional completo da aplicação e validações de integridade no SQL Server.