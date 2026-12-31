-- apih_nota_guardar marca `edit` al editar una nota: el campo faltaba en el catálogo.
insert into public.apih_campos (lista, campo) values
  ('APIH_Notas', 'edit')
on conflict do nothing;
