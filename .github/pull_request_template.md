## Summary / Resumen
- What changed / Que cambio:
- Why this change is needed / Por que se necesita este cambio:
- Scope (tables/functions/policies affected) / Alcance (tablas/funciones/politicas afectadas):

## Risk & Rollback / Riesgo y Rollback
- Risk level / Nivel de riesgo: `low` / `medium` / `high`
- Potential impact / Impacto potencial:
- Rollback plan / Plan de rollback:

## Migration Checklist / Checklist de Migracion
- [ ] A new migration was created using `supabase migration new <name>` / Se creo una nueva migracion con `supabase migration new <name>`
- [ ] Existing applied migrations were **not** modified / No se modificaron migraciones ya aplicadas
- [ ] Migration SQL is focused to one logical change / El SQL de la migracion esta enfocado en un solo cambio logico
- [ ] Naming uses `snake_case` and explicit names for constraints/indexes when relevant / La nomenclatura usa `snake_case` y nombres explicitos para constraints/indexes cuando aplica
- [ ] Migration was tested locally before opening this PR / La migracion se probo localmente antes de abrir este PR
- [ ] No secrets or credentials were added to SQL or committed files / No se agregaron secretos o credenciales al SQL ni a archivos versionados

## RLS & Security Checklist / Checklist de RLS y Seguridad
- [ ] RLS impact was reviewed for all affected tables / Se reviso el impacto de RLS en todas las tablas afectadas
- [ ] Policies were added/updated when required / Se agregaron o actualizaron politicas cuando fue necesario
- [ ] Policy coverage was manually verified for expected roles (e.g. anon/authenticated/service role) / Se verifico manualmente la cobertura de politicas para roles esperados (ej. anon/authenticated/service role)
- [ ] Permission changes (`GRANT`/`REVOKE`) were reviewed if applicable / Se revisaron cambios de permisos (`GRANT`/`REVOKE`) si aplicaba

## Performance Checklist / Checklist de Performance
- [ ] Indexes were added/updated for new query-heavy columns when needed / Se agregaron o actualizaron indexes para columnas de consultas intensivas cuando fue necesario
- [ ] Query impact was considered for changed views/functions/policies / Se considero el impacto en consultas para cambios en vistas/funciones/politicas

## Validation / Validacion
- [ ] `supabase migration list` reviewed (local vs remote state is aligned) / Se reviso `supabase migration list` (estado local y remoto alineado)
- [ ] App behavior validated with the updated schema / Se valido el comportamiento de la app con el esquema actualizado
- [ ] Manual verification notes are included below / Se incluyen notas de verificacion manual abajo

## Manual Verification Notes / Notas de Verificacion Manual
- Steps run / Pasos ejecutados:
- Result / Resultado:

## Additional Context (Optional) / Contexto Adicional (Opcional)
- Related issue(s) / Issue(s) relacionado(s):
- Follow-up work / Trabajo de seguimiento:
