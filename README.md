# Algashop

Monorepo do **Algashop**, uma loja virtual de referência construída com microserviços Java/Spring Boot, frontends Angular e Spring MVC + Thymeleaf, Service Discovery com Eureka, configuração externalizada no AWS Parameter Store/Secrets Manager (LocalStack em desenvolvimento) e infraestrutura local completa via Docker Compose.

Cada microserviço é um **submodule Git independente**, com ciclo de vida, build, testes e imagem Docker próprios. Este repositório concentra a infraestrutura local, os frontends, o script de cobertura e o compose que amarra tudo.

## Sumário

- [Arquitetura](#arquitetura)
- [Serviços](#serviços)
- [Detalhes dos microserviços](#detalhes-dos-microserviços)
  - [service-registry](#service-registry)
  - [authorization-server](#authorization-server)
  - [ordering](#ordering)
  - [billing](#billing)
  - [billing-scheduler](#billing-scheduler)
  - [product-catalog](#product-catalog)
  - [gateway-admin](#gateway-admin)
  - [gateway-ecommerce](#gateway-ecommerce)
- [Frontends](#frontends)
- [Infraestrutura local](#infraestrutura-local)
- [Perfis e configuração](#perfis-e-configuração)
- [Execução](#execução)
- [Build das imagens](#build-das-imagens)
- [Testes e cobertura](#testes-e-cobertura)
- [Estrutura do repositório](#estrutura-do-repositório)
- [Fluxo de trabalho com submodules](#fluxo-de-trabalho-com-submodules)

## Arquitetura

O Algashop segue uma arquitetura de microserviços com BFFs (Backend For Frontend), Service Discovery e autenticação centralizada:

```text
apps/admin (Angular)  ──▶ gateway-admin (9998)  ──▶ product-catalog / ordering / billing / authorization-server
apps/ecommerce (MVC)  ──▶ gateway-ecommerce (9999) ──▶ product-catalog / ordering / billing / authorization-server

authorization-server (8081) ── OAuth2/OIDC, JWT e gestão de usuários
service-registry (8761)     ── Eureka: registro e descoberta de serviços
PostgreSQL                   ── authorization-server, ordering e billing
MongoDB (replica set)        ── product-catalog
Redis                        ── rate limit, cache, sessões e dados efêmeros
LocalStack                   ── SSM Parameter Store, Secrets Manager e S3
WireMock                     ── stub da API Rapidex (frete)
Fastpay                      ── gateway de pagamentos
Mailpit                      ── captura de e-mails em desenvolvimento
```

Os gateways validam o JWT emitido pelo `authorization-server` e encaminham o token original aos microserviços, que também validam o token como Resource Server. A comunicação service-to-service usa Eureka (`lb://...`) e, quando necessário, OAuth2 `client_credentials`.

## Serviços

| Serviço | Porta | Repositório | Responsabilidade principal | Persistência |
|---------|------:|-------------|----------------------------|--------------|
| [service-registry](microservices/service-registry) | `8761` | [algashop-service-registry](https://github.com/eskokado/algashop-service-registry) | Servidor Eureka para descoberta de serviços | Em memória |
| [authorization-server](microservices/authorization-server) | `8081` | [authorization-server](https://github.com/eskokado/authorization-server) | OAuth2/OIDC, JWT, login, consentimento e usuários | PostgreSQL `authorization_server` |
| [ordering](microservices/ordering) | `8080` | [ordering](https://github.com/eskokado/ordering) | Clientes, carrinho, checkout, pedidos e frete | PostgreSQL `ordering` + Redis |
| [billing](microservices/billing) | `8082` | [billing](https://github.com/eskokado/billing) | Faturas, pagamentos, cartões de crédito e webhook Fastpay | PostgreSQL `billing` + Redis |
| [billing-scheduler](microservices/billing-scheduler) | — | [billing-scheduler](https://github.com/eskokado/billing-scheduler) | Job *short-lived* que cancela pagamentos de faturas expiradas | PostgreSQL `billing` |
| [product-catalog](microservices/product-catalog) | `8084` | [product-catalog](https://github.com/eskokado/product-catalog) | Categorias, produtos, imagens e upload de arquivos | MongoDB `product_catalog` + Redis + S3 |
| [gateway-admin](microservices/gateway-admin) | `9998` | [gateway-admin](https://github.com/eskokado/gateway-admin) | BFF do Admin, roteamento, rate limit e circuit breaker | Redis (rate limit) |
| [gateway-ecommerce](microservices/gateway-ecommerce) | `9999` | [gateway-ecommerce](https://github.com/eskokado/gateway-ecommerce) | BFF da loja, agregação da home, roteamento e cache | Redis (rate limit/cache) |
| [apps/admin](apps/admin) | `4200` | Monorepo | Frontend Angular do Admin | — |
| [apps/ecommerce](apps/ecommerce) | `9080` | Monorepo | Loja virtual Spring MVC + Thymeleaf | Redis (sessão/estado) |

> Todas as aplicações Java usam **Java 25** e **Spring Boot 4.x** com Gradle Wrapper próprio.

## Detalhes dos microserviços

### service-registry

Servidor **Eureka** do ecossistema. Não possui banco de dados; mantém o registro dos serviços em memória e expõe o painel e os endpoints de health/info.

| Item | Valor |
|------|-------|
| Stack | Java 25, Spring Boot 4.1.x, Spring Cloud Netflix Eureka Server |
| Porta | `8761` |
| Endpoints | `GET /` (dashboard Eureka), `GET /actuator/health`, `GET /actuator/info` |
| Clientes | Todos os microserviços registram-se; os gateways usam `lb://` para resolver instâncias |
| Docker | Imagem `algashop/service-registry:dev`, healthcheck TCP na porta `8761` |
| Testes | `./gradlew test`; cobertura via `check_coverage.py` |

### authorization-server

Provedor **OAuth2/OIDC** central. Emite JWT, gerencia usuários, login/consentimento, troca e recuperação de senha, sessões em banco e chaves de assinatura RSA externalizadas.

| Item | Valor |
|------|-------|
| Stack | Java 25, Spring Boot 4.0.x, Spring Authorization Server, Spring Security, Spring Data JPA, Flyway, Spring Session JDBC, Thymeleaf |
| Porta / host | `8081` / `auth.algashop.local` |
| Issuer | `http://auth.algashop.local:8081` |
| Banco | PostgreSQL `authorization_server` |
| Segredos | Chave RSA em `/config/algashop/authorization-server/rsa-key` (Secrets Manager) e credenciais do banco |
| E-mail | Mailpit (`algashop-mailpit:1025`) para fluxos de senha |
| Descoberta | Cliente Eureka |

**Clientes OAuth2 configurados:**

- `algashop-admin-web`: `authorization_code`, cliente público, usado pelo Admin Angular.
- `algashop-ecommerce-web`: `authorization_code` + `refresh_token`, usado pela loja.
- `algashop-ecommerce-m2m`: `client_credentials` (`products:read`, `categories:read`, `users:write`, `shipping-costs:preview`).
- `algashop-ordering-service`: `client_credentials` (`products:read`).
- `algashop-test`: `client_credentials` para testes e ferramentas.

**Endpoints principais:**

| Recurso | Endpoints |
|---------|-----------|
| OIDC/OAuth2 | `/oauth2/**`, `/.well-known/**`, `/login`, `/logout`, `/oauth2/consent` |
| Usuários (admin) | `GET/POST /api/v1/users`, `GET/PUT/DELETE /api/v1/users/{userId}` |
| Meu perfil | `GET/PUT/DELETE /api/v1/users/me`, `POST /api/v1/users/me/password-change` |
| Senha pública | `GET/POST /change-password`, `GET/POST /forgot-password` |

**Regras de acesso:** tipos `CUSTOMER`, `MANAGER` e `OPERATOR`; `Manager` gerencia `Manager`/`Operator`; clientes (`CUSTOMER`) não ficam visíveis na listagem administrativa e só podem ser consultados por quem tem permissão de visualização (`SecurityChecks.canViewUser`).

**Testes:** unitários e de integração com Testcontainers/PostgreSQL; cobertura via `python3 check_coverage.py authorization-server`.

### ordering

Microserviço de **pedidos, clientes, carrinho e checkout**. Integra com o catálogo para obter produtos e com a Rapidex para calcular frete.

| Item | Valor |
|------|-------|
| Stack | Java 25, Spring Boot 4.0.x, Spring Data JPA, Flyway, Redis, Eureka, OAuth2 Resource Server + Client Credentials |
| Porta | `8080` |
| Banco | PostgreSQL `ordering` |
| Redis | Database configurável (padrão `1` nos parâmetros locais) |
| Integrações | `product-catalog` via Eureka (`lb://product-catalog` + `products:read`), Rapidex (WireMock em desenvolvimento), `authorization-server` para JWT |

**Endpoints principais:**

| Recurso | Endpoints |
|---------|-----------|
| Clientes | `GET /api/v1/customers`, `GET /api/v1/customers/{customerId}`, `GET /api/v1/customers/{customerId}/shopping-cart` |
| Meu cadastro | `GET/POST/PUT /api/v1/customers/me` |
| Carrinho | `GET/POST/DELETE /api/v1/customers/me/shopping-cart`, `GET/POST/DELETE .../items`, `DELETE .../items/{itemId}` |
| Pedidos | `GET /api/v1/orders`, `GET /api/v1/orders/{orderId}`, `GET/POST /api/v1/customers/me/orders` |
| Checkout | `POST /api/v1/customers/me/orders` com `application/vnd.order-with-product.v1+json` ou `application/vnd.order-with-shopping-cart.v1+json` |
| Frete | `POST /api/v1/shipping-cost-previews` |

**Frete:** provedor `RAPIDEX`; em desenvolvimento o WireMock simula a API. Há fallback configurado (`cost: 20.0`, `estimated-days: 10`).

**Testes:** `./gradlew test`, `./gradlew integrationTest`; o script de cobertura sobe o WireMock automaticamente quando necessário.

### billing

Microserviço de **faturamento e pagamentos**. Emite faturas, processa pagamentos, gerencia cartões de crédito tokenizados e recebe webhooks do gateway Fastpay.

| Item | Valor |
|------|-------|
| Stack | Java 25, Spring Boot 4.0.x, Spring Data JPA, Flyway, Redis, Eureka, OAuth2 Resource Server |
| Porta | `8082` |
| Banco | PostgreSQL `billing` |
| Redis | Database `1` |
| Integrações | Fastpay (cartões e pagamentos), webhook Fastpay, `authorization-server` para JWT, Eureka |

**Endpoints principais:**

| Recurso | Endpoints |
|---------|-----------|
| Fatura por pedido | `POST/GET /api/v1/orders/{orderId}/invoice` |
| Minha fatura | `GET /api/v1/customers/me/orders/{orderId}/invoice` |
| Meus cartões | `GET/POST /api/v1/customers/me/credit-cards`, `GET/DELETE /api/v1/customers/me/credit-cards/{creditCardId}` |
| Webhook | `POST /api/v1/webhooks/fastpay` |

**Pagamentos:** o provedor é configurável (`FASTPAY` ou `FAKE`). A implementação Fastpay trata `404` ao excluir um cartão já removido no gateway sem propagar erro.

**Testes:** `./gradlew test`, `./gradlew integrationTest` (Testcontainers/WireMock); cobertura via `python3 check_coverage.py billing`.

### billing-scheduler

Job **short-lived** responsável por cancelar pagamentos de faturas expiradas. Executa uma vez na inicialização (`CancelExpiredInvoicesRunner`), processa os registros via JDBC e encerra com código `0`.

| Item | Valor |
|------|-------|
| Stack | Java 25, Spring Boot 4.0.x, Spring JDBC, RestClient, AWS Parameter Store/Secrets Manager |
| Servidor HTTP | Não possui: `spring-boot-starter-tomcat` é excluído |
| Banco | PostgreSQL `billing` |
| Integração | Fastpay (cancelamento de pagamentos) |
| Ciclo de vida | Executa e encerra; no Compose não possui healthcheck nem porta exposta |

> Por ser um job, o `billing-scheduler` aparece como `Exited (0)` após a execução. Isso é esperado e não representa falha. Para execução periódica seria necessário reativar `@EnableScheduling`/`@Scheduled` no código.

**Testes:** `./gradlew test`, `./gradlew integrationTest`; cobertura via `python3 check_coverage.py billing-scheduler`.

### product-catalog

Catálogo de **categorias, produtos, imagens e uploads**. Usa MongoDB com replica set, cache Redis, armazenamento S3 (LocalStack) e testes de contrato.

| Item | Valor |
|------|-------|
| Stack | Java 25, Spring Boot 4.0.x, Spring Data MongoDB, Redis, AWS S3, Eureka, OAuth2 Resource Server, Spring Cloud Contract |
| Porta | `8084` no perfil `docker` (base usa porta aleatória) |
| MongoDB | Replica set `rs0` com 3 nós; database `product_catalog` |
| Redis | Database `0`; cache habilitado no perfil Docker |
| S3 | Bucket `algashop-product-image` (LocalStack) |
| Descoberta | Eureka |

**Endpoints principais:**

| Recurso | Endpoints |
|---------|-----------|
| Categorias | `GET/POST /api/v1/categories`, `GET/PUT/DELETE /api/v1/categories/{categoryId}` |
| Produtos | `GET/POST /api/v1/products`, `GET/PUT /api/v1/products/{productId}`, `PUT/DELETE /api/v1/products/{productId}/enable`, `POST /api/v1/products/{productId}/restock`, `POST /api/v1/products/{productId}/withdraw` |
| Imagens | `GET/POST /api/v1/products/{productId}/images`, `GET/DELETE /api/v1/products/{productId}/images/{imageId}`, `PUT .../{imageId}/primary` |
| Upload | `POST /api/v1/upload-requests` |

**Carga inicial:** `DataLoader` importa `db/testdata/categories.json` e `db/testdata/products.json`; no Docker o `auto-delete` recria as coleções a cada subida.

**Testes:** `./gradlew test`, `./gradlew contractTest`, `./gradlew integrationTest`; cobertura via `python3 check_coverage.py product-catalog`.

### gateway-admin

BFF (Backend For Frontend) do **Admin**. Ponto de entrada único para o frontend Angular, validando o JWT e encaminhando as chamadas aos microserviços.

| Item | Valor |
|------|-------|
| Stack | Java 25, Spring Boot 4.0.x, Spring Cloud Gateway Server WebFlux, Eureka, Redis Rate Limiter, Resilience4j, OAuth2 Resource Server |
| Porta / host | `9998` / `admin-api.algashop.local` |
| Redis | Database `4` (rate limit) |
| Configuração | AWS Parameter Store/Secrets Manager (LocalStack em dev) |

**Rotas:**

| Recurso | Destino | Endpoints |
|---------|---------|-----------|
| Categorias | `product-catalog` | `GET/POST/PUT /api/v1/categories/**` |
| Produtos (lista) | `product-catalog` | `GET /api/v1/products` com remoção de atributos pesados |
| Produtos, imagens e uploads | `product-catalog` | `GET/POST/PUT/DELETE /api/v1/products/**`, `/api/v1/upload-requests/**` |
| Clientes e pedidos | `ordering` | `GET /api/v1/customers/**`, `GET /api/v1/orders/**` |
| Fatura do pedido | `billing` | `GET /api/v1/orders/{orderId}/invoice` |
| Usuários | `authorization-server` | `GET/POST/PUT /api/v1/users/**` |

**Resiliência e segurança:** retry para `GET/PUT` em `502/500/504`, rate limit por usuário (`sub` do JWT), circuit breaker nas rotas do `ordering`, CORS para `http://admin.algashop.local:4200`, validação JWT e repasse do token aos serviços.

**Testes:** `./gradlew test`, `./gradlew integrationTest`; o perfil `test` desabilita AWS e usa Redis/auth locais. Cobertura via `python3 check_coverage.py gateway-admin`.

### gateway-ecommerce

BFF da **loja virtual**. Roteia chamadas para catálogo, pedidos, faturamento e usuários, além de agregar os dados da home em um único endpoint.

| Item | Valor |
|------|-------|
| Stack | Java 25, Spring Boot 4.0.x, Spring Cloud Gateway Server WebFlux, Eureka, Redis, Resilience4j, OAuth2 Resource Server |
| Porta | `9999` |
| Redis | Database `3` (rate limit) |
| Cache | `LocalResponseCache` de 5 minutos / 30 MB nas rotas de catálogo |

**Rotas principais:**

| Recurso | Destino |
|---------|---------|
| Faturas e cartões | `billing` (`/api/v1/customers/me/orders/**`, `/api/v1/customers/me/credit-cards/**`) |
| Webhooks | `billing` (`/api/v1/webhooks/**`) |
| Clientes, carrinho e frete | `ordering` (`/api/v1/customers/**`, `/api/v1/shipping-cost-previews`) |
| Produtos e categorias | `product-catalog` (`/api/v1/products/**`, `/api/v1/categories/**`) |
| Usuários | `authorization-server` (`/api/v1/users/**`) |

**BFF da home:** `GET /api/v1/ecommerce/home` agrega `products?hasDiscount=true` e `categories` via `lb://product-catalog`. Exige as authorities `SCOPE_products:read` e `SCOPE_categories:read`.

**Resiliência:** retry, rate limit por usuário, circuit breaker nas rotas do `ordering` e cache local de respostas do catálogo.

**Testes:** `./gradlew test`, `./gradlew integrationTest`; cobertura via `python3 check_coverage.py gateway-ecommerce`.

## Frontends

### apps/admin

Frontend **Angular** do painel administrativo, servido por Nginx em produção e publicado na porta `4200` pelo Compose.

- Autenticação OAuth2/OIDC com o client público `algashop-admin-web`.
- Consome o `gateway-admin` em `http://admin-api.algashop.local:9998`.
- Scripts: `npm start`, `npm run build`, `npm run build:prod`, `npm test` (Playwright).
- Imagem Docker: `algashop/algashop-admin:dev`.

### apps/ecommerce

Loja virtual **Spring MVC + Thymeleaf** com login OAuth2, sessão em Redis e integração com o gateway de e-commerce.

- Porta `9080`, host `algashop.local`.
- Clients OAuth2: `algashop-ecommerce-web` (authorization_code) e `algashop-ecommerce-m2m` (client_credentials).
- Consome o `gateway-ecommerce` (`http://algashop-gateway-ecommerce:9999` no Docker).
- Usa Redis (database `4`) para sessão/estado e Fastpay para tokenização de cartão.
- Imagem Docker: `algashop/algashop-ecommerce:dev`.

## Infraestrutura local

O Compose é dividido em:

- `docker-compose.tools.yml`: infraestrutura (PostgreSQL, Redis, MongoDB, LocalStack, WireMock, Fastpay, Mailpit).
- `docker-compose.services.yml`: microserviços e frontends.
- `docker-compose.yml`: inclui os dois arquivos, permitindo subir tudo com um único comando.

| Componente | Porta(s) | Uso |
|------------|----------|-----|
| PostgreSQL 17 | `5432` | Bancos `authorization_server`, `ordering` e `billing` |
| Redis 8.4 | `6379` | Rate limit, cache, sessões e dados efêmeros (senha `algashop`) |
| MongoDB 8 (3 nós) | `27017`, `27018`, `27019` | Replica set `rs0` do `product-catalog` |
| LocalStack 4.13 | `4566` | SSM Parameter Store, Secrets Manager e S3 |
| WireMock | `8787` (host) | Stub da API Rapidex |
| Fastpay | `9995` | Gateway de pagamentos fake |
| Mailpit | `1025` (SMTP), `8025` (UI) | Captura de e-mails |
| service-registry | `8761` | Eureka |
| authorization-server | `8081` | OAuth2/OIDC |
| ordering | `8080` | Pedidos |
| billing | `8082` | Faturamento |
| product-catalog | `8084` | Catálogo |
| gateway-admin | `9998` | BFF Admin |
| gateway-ecommerce | `9999` | BFF Loja |
| apps/admin | `4200` | Angular Admin |
| apps/ecommerce | `9080` | Loja Thymeleaf |

**Credenciais locais:**

- PostgreSQL: usuário `postgres`, senha `postgres` (o script `etc/postgres/init-user-db.sh` cria os bancos).
- Redis: senha `algashop`.
- LocalStack: access key `test`, secret key `test`, região `us-east-1`.

Os parâmetros e segredos do LocalStack são carregados por `etc/aws/init.sh` a partir de `etc/aws/parameters.csv` e `etc/aws/secrets.csv`; as imagens do catálogo ficam em `etc/images` e são publicadas no bucket `algashop-product-image`.

**Ordem de subida:** o `docker-compose.services.yml` declara `depends_on` com healthchecks. Em especial:

- `authorization-server` aguarda PostgreSQL e LocalStack; `ordering`, `billing` e `product-catalog` aguardam o auth server.
- `billing` aguarda PostgreSQL, Redis, LocalStack, auth server e Fastpay.
- `product-catalog` aguarda o `mongodb-init` concluir a configuração do replica set.
- `gateways` aguardam `service-registry` saudável, auth server e Redis (quando usado).
- `admin-app` aguarda `gateway-admin`; `ecommerce-app` aguarda `gateway-ecommerce`.

## Perfis e configuração

Cada serviço usa três grupos de perfis:

| Grupo | Composição | Uso |
|-------|------------|-----|
| `development` | `base` + `development-env` | Execução local com LocalStack |
| `docker` | `base` + `development-env` + `docker-env` | Containers no Compose |
| `production` | `base` + `production-env` | Produção, com variáveis de ambiente |

No perfil `development-env`, os serviços importam configuração do AWS:

```yaml
spring:
  config:
    import:
      - aws-secretsmanager:/secret/algashop/<servico>/...?prefix=<prefixo>.secrets...
      - aws-parameterstore:/config/algashop/<servico>?prefix=<prefixo>.params
      - aws-parameterstore:/config/algashop/shared?prefix=shared.params
  cloud:
    aws:
      endpoint: http://algashop-localstack:4566
      region:
        static: us-east-1
      credentials:
        access-key: test
        secret-key: test
```

Convenções:

- Parâmetros: `/config/algashop/<servico>` → propriedades `<prefixo>.params.*`.
- Segredos: `/secret/algashop/<servico>/...` → propriedades `<prefixo>.secrets.*`.
- Compartilhados: `/config/algashop/shared` → `shared.params.auth-server-url` e `shared.params.service-registry-url`.

O perfil de teste (`test`) desabilita `parameterstore` e `secretsmanager` e usa valores locais, permitindo rodar os testes sem LocalStack.

Em produção, os valores vêm de variáveis de ambiente, como `DATASOURCE_JDBC_URL`, `DATASOURCE_USERNAME`, `DATASOURCE_PASSWORD`, `REDIS_HOST`, `REDIS_PORT`, `REDIS_PASSWORD`, `REDIS_DATABASE`, `AUTHORIZATION_SERVER_URL`, `SERVICE_REGISTRY_URL`, `FASTPAY_HOSTNAME`, `FASTPAY_PRIVATE_TOKEN`, `FASTPAY_WEBHOOK_URL`, `HTTP_CONNECT_TIMEOUT`, `HTTP_RESPONSE_TIMEOUT` e `CORS_ALLOWED_ORIGINS` (gateway-admin).

## Execução

### Pré-requisitos

- Java 25 (toolchain do Gradle)
- Docker e Docker Compose v2
- Python 3 (opcional, para cobertura)
- Node 20 (apenas para o Admin)

### Clonar e inicializar submodules

```bash
git clone git@github.com:eskokado/algashop.git
cd algashop
git submodule update --init --recursive
```

Se o repositório já estiver clonado:

```bash
git submodule update --init --recursive
```

### Hosts locais

Adicione ao `/etc/hosts` (Linux/macOS) ou `C:\Windows\System32\drivers\etc\hosts` (Windows):

```text
127.0.0.1 auth.algashop.local
127.0.0.1 admin-api.algashop.local
127.0.0.1 admin.algashop.local
127.0.0.1 algashop.local
```

### Subir o stack completo

```bash
docker compose -f docker-compose.services.yml up -d
# ou, usando o compose raiz que inclui tools + services:
docker compose up -d
```

Acompanhe a subida e a saúde:

```bash
docker compose -f docker-compose.services.yml ps
docker compose -f docker-compose.services.yml logs -f algashop-ordering
```

Pontos de acesso:

| Aplicação | URL |
|-----------|-----|
| Loja | http://algashop.local:9080 |
| Admin | http://localhost:4200 |
| Auth Server | http://auth.algashop.local:8081 |
| Gateway Admin | http://admin-api.algashop.local:9998 |
| Gateway Ecommerce | http://localhost:9999 |
| Eureka | http://localhost:8761 |
| Mailpit | http://localhost:8025 |
| WireMock | http://localhost:8787 |
| Fastpay | http://localhost:9995 |
| LocalStack | http://localhost:4566 |

Para derrubar:

```bash
docker compose -f docker-compose.services.yml down
# removendo volumes (bancos e mongo):
docker compose -f docker-compose.services.yml down -v
```

> O `billing-scheduler` é um job: após executar, ele aparece como `Exited (0)`. Isso é esperado.

### Rodar um serviço localmente

Escolha o submodule e execute o wrapper:

```bash
cd microservices/ordering
SPRING_PROFILES_ACTIVE=development ./gradlew bootRun
```

Para o perfil Docker/containers, a infraestrutura precisa estar no ar e o hostname do serviço deve ser resolvido (por exemplo, `algashop-localstack`, `algashop-postgres`). Em geral, use o Compose para o stack completo.

## Build das imagens

Cada microserviço possui um wrapper Gradle e uma task `dockerBuild`:

```bash
cd microservices/billing
./gradlew dockerBuild
```

> **Atenção:** as tasks `dockerBuild` usam `docker buildx` com múltiplas plataformas e **sem `--load`**. O resultado fica no cache do Buildx e não substitui automaticamente a imagem local. Para desenvolvimento local, use o script da raiz:

```bash
./build-dev-docker.sh
```

O script compila os JARs (`bootJar`) e gera imagens locais no formato `algashop/<servico>:dev` e `algashop/algashop-{admin,ecommerce}:dev`, prontas para o Compose.

## Testes e cobertura

Cada microserviço possui:

- `test`: testes unitários (exclui `*IntegrationTest` nos gateways).
- `integrationTest`: testes de integração (`*IntegrationTest`) com Testcontainers/WireMock quando necessário.
- `contractTest`: testes de contrato Spring Cloud Contract no `product-catalog` e `ordering`.
- `check`: combina os testes e a verificação de cobertura.

Exemplos:

```bash
cd microservices/billing
./gradlew test
./gradlew integrationTest
./gradlew check
```

Na raiz, o script de cobertura orquestra os serviços:

```bash
# todos os serviços
python3 check_coverage.py

# serviços específicos
python3 check_coverage.py authorization-server
python3 check_coverage.py gateway-admin gateway-ecommerce
python3 check_coverage.py product-catalog ordering
```

O script executa as tasks de teste configuradas para cada serviço, gera o relatório JaCoCo e valida o mínimo de **95% por classe** (linhas e branches). O `ordering` sobe o WireMock automaticamente quando necessário; `product-catalog` inclui `contractTest`; os gateways incluem `integrationTest`.

Relatórios:

- HTML: `build/reports/jacoco/test/html/index.html`
- XML: `build/reports/jacoco/test/jacocoTestReport.xml`

## Estrutura do repositório

```text
algashop/
├── apps/
│   ├── admin/                  # frontend Angular (Nginx)
│   └── ecommerce/              # loja Spring MVC + Thymeleaf
├── microservices/
│   ├── authorization-server/   # submodule
│   ├── billing/                # submodule
│   ├── billing-scheduler/      # submodule
│   ├── gateway-admin/          # submodule
│   ├── gateway-ecommerce/      # submodule
│   ├── ordering/               # submodule
│   ├── product-catalog/        # submodule
│   └── service-registry/       # submodule
├── etc/
│   ├── aws/                    # init.sh, parameters.csv, secrets.csv, S3
│   ├── images/                 # imagens enviadas ao bucket S3
│   ├── postgres/               # init-user-db.sh
│   └── wiremock/               # mappings da Rapidex
├── template/                   # template de novos serviços
├── build-dev-docker.sh         # build local das imagens
├── check_coverage.py           # runner de testes e cobertura
├── docker-compose.tools.yml    # infraestrutura
├── docker-compose.services.yml # microserviços e frontends
└── docker-compose.yml          # include de tools + services
```

## Fluxo de trabalho com submodules

Cada microserviço é um repositório Git independente. O fluxo recomendado:

```bash
cd microservices/billing
git status
git add <arquivos>
git commit -m "fix(billing): descrição"
git push origin main

cd ../..
git add microservices/billing
git commit -m "chore(submodules): atualiza ponteiro do billing"
git push origin main
```

O commit no monorepo registra o novo SHA do submodule. Sempre faça push no repositório do serviço antes de atualizar o ponteiro no monorepo.

### Checklist rápido

```bash
# 1. atualizar todos os submodules
git submodule update --init --recursive

# 2. subir infraestrutura + serviços
docker compose -f docker-compose.services.yml up -d

# 3. validar saúde
docker compose -f docker-compose.services.yml ps

# 4. rodar cobertura de um serviço
python3 check_coverage.py gateway-ecommerce

# 5. derrubar
docker compose -f docker-compose.services.yml down
```
