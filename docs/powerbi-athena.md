# Power BI + Amazon Athena (somente leitura)

Acesso aos marts da Câmara. A infraestrutura está em `environments/<env>/bi.tf`
(workgroup e política) e `global/bi.tf` (grupo e role do gateway).

## Ordem de aplicação

1. Merge em `develop` (CI aplica dev) e depois em `main` (CI aplica prod).
2. Só então, à mão: `cd global && terraform init && terraform apply`.
   O apply de `global/` falha se as duas políticas ainda não existirem.

## Chave do `bi-user` (manual, fora do Terraform)

Com um usuário administrador:

```bash
aws iam create-access-key --user-name bi-user
```

O segredo aparece uma única vez. Guarde-o em um cofre de senhas, nunca no
repositório. Para rotacionar, crie a nova chave, troque no perfil e apague a
antiga (`aws iam delete-access-key`).

## Perfil local

Na máquina do Power BI Desktop:

```bash
aws configure --profile powerbi
# Access key ID e secret do passo anterior; region: us-east-1; output: json
```

## DSN ODBC

Instale o driver Amazon Athena ODBC 2.x e crie um DSN de 64 bits por ambiente.
Substitua `<env>` por `dev` ou `prod`.

| Campo | Valor |
|---|---|
| Data Source Name | `athena-bi-<env>` |
| Authentication Type | `IAM Profile` |
| AWS Profile | `powerbi` |
| Region | `us-east-1` |
| Catalog | `AwsDataCatalog` |
| Database (Schema) | `dataplatform-camara-<env>-db-marts` |
| Workgroup | `dataplatform-bi-<env>` |
| S3 Output Location | `s3://dataplatform-camara-<env>-db/athena-results/bi/` |
| Encryption Options | `SSE_S3` |

No Power BI: **Obter dados > Amazon Athena**, informe o DSN e escolha
**Use Data Source Configuration**.

Libere a saída para as portas 443 e 444 (a 444 transmite os resultados).

O workgroup impõe o local de saída e a criptografia, cancela consultas que
leiam mais de 1 GB, e os resultados expiram em 7 dias.

## Gateway (futuro)

A instância EC2 Windows ainda não existe. Ao criá-la, associe o instance profile
`dataplatform_bi_gateway_prod` e use no DSN `Authentication Type = Instance
Profile`, sem chave de acesso. Essa role só alcança prod.

## Teste

Em um DSN de prod (ou dev):

1. Deve funcionar:

   ```sql
   SELECT count(*) FROM "dataplatform-camara-prod-db-marts"."dim_deputados";
   ```

2. Deve falhar com `AccessDenied` (ou erro de permissão do Glue):

   ```sql
   SELECT count(*) FROM "dataplatform-camara-prod-db-raw"."blocos__blocos";
   ```

Os nomes dos outros bancos aparecem no navegador, mas as tabelas deles não podem
ser lidas.
