CREATE OR REPLACE FUNCTION private.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  meta_username text;
  email_base text;
  fallback_username text;
begin
  meta_username := lower(nullif(trim(new.raw_user_meta_data->>'username'), ''));

  email_base := lower(regexp_replace(split_part(coalesce(new.email, ''), '@', 1), '[^a-zA-Z0-9_]+', '', 'g'));
  email_base := trim(both '_' from email_base);
  if email_base = '' then
    email_base := 'cultivator';
  end if;

  fallback_username := left(email_base, 13) || '_' || left(replace(new.id::text, '-', ''), 6);

  insert into public.profiles (
    user_id,
    display_name,
    username,
    date_of_birth,
    phone_number
  )
  values (
    new.id,
    coalesce(nullif(trim(new.raw_user_meta_data->>'full_name'), ''), 'New Cultivator'),
    coalesce(meta_username, fallback_username),
    nullif(new.raw_user_meta_data->>'dob', '')::date,
    nullif(trim(new.raw_user_meta_data->>'phone'), '')
  )
  on conflict (user_id) do update set
    display_name = excluded.display_name,
    username = coalesce(excluded.username, public.profiles.username),
    date_of_birth = coalesce(excluded.date_of_birth, public.profiles.date_of_birth);

  return new;
end;
$function$;
