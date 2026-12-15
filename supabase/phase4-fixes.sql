-- תיקוני שלב 4: נהג יכול להפוך איסוף עצמי למשלוח ולערוך סוג מבנה, מעלית ומדרגות.
-- מרחיב את הפונקציה driver_update_order משלב 2. רק השדות האלה מותרים, ורק לנהג המשובץ להזמנה (או למשרד ואדמין).
-- אפשר להריץ שוב ושוב. לביטול: להריץ מחדש את הגרסה מ-phase2.sql.
create or replace function public.driver_update_order(p_order_id text, p_patch jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_type text := public.my_type();
  v_o jsonb;
  v_t jsonb;
  k text;
begin
  if v_type is null then
    raise exception 'אין הרשאה' using errcode = '42501';
  end if;
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' then
    raise exception 'אין מה לעדכן' using errcode = '22023';
  end if;
  for k in select jsonb_object_keys(p_patch) loop
    if k not in ('street', 'houseNo', 'city', 'floor', 'apt', 'phones', 'totalManual',
                 'building', 'elevator', 'stairs', 'delivery', 'window', 'feeManual') then
      raise exception 'אי אפשר לעדכן את השדה %', k using errcode = '42501';
    end if;
  end loop;
  -- נהג יכול רק להפוך איסוף עצמי למשלוח, לא להפך
  if p_patch ? 'delivery' and p_patch->>'delivery' is distinct from 'משלוח' then
    raise exception 'אפשר רק להפוך למשלוח' using errcode = '42501';
  end if;

  select data into v_o from public.docs where path = 'orders/' || p_order_id;
  if v_o is null then
    raise exception 'ההזמנה לא נמצאה' using errcode = 'P0002';
  end if;

  if v_type = 'נהג' then
    select data into v_t from public.docs where path = 'track/' || p_order_id;
    if coalesce(v_o->>'assigneeId', '') <> v_uid::text
       and coalesce(v_t->>'pickupDriverId', '') <> v_uid::text then
      raise exception 'רק הנהג המשובץ להזמנה יכול לעדכן אותה' using errcode = '42501';
    end if;
  elsif v_type not in ('אדמין', 'משרד') then
    raise exception 'אין הרשאה' using errcode = '42501';
  end if;

  update public.docs
     set data = data || p_patch, updated_at = now()
   where path = 'orders/' || p_order_id;
end $$;
revoke all on function public.driver_update_order(text, jsonb) from public, anon;
grant execute on function public.driver_update_order(text, jsonb) to authenticated;
