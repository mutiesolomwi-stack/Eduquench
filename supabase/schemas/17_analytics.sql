-- School analytics for admins. One read-only function returns everything the dashboard shows, in Nairobi time.
-- Only a school admin of that school (or a system admin) gets an answer; anyone else gets null.
create function public.rpc_school_analytics(p_actor uuid, p_org uuid) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare r jsonb;
begin
  if not private.can_link_guardian(p_actor, p_org) then return null; end if;
  with att as (
    select ar.student_id, s.class_id, s.starts_at, (ar.effective_status in ('verified_present','late','left_early','excused')) as present
    from public.attendance_records ar join public.sessions s on s.id = ar.session_id where ar.org_id = p_org),
  per_student as (
    select a.student_id, a.class_id, count(*) as total, count(*) filter (where a.present) as attended from att a group by a.student_id, a.class_id)
  select jsonb_build_object(
    'students', (select count(distinct e.student_id) from public.enrollments e where e.org_id = p_org and e.status = 'approved'),
    'classes', (select count(*) from public.classes c where c.org_id = p_org),
    'sessions_held', (select count(*) from public.sessions s join public.classes c on c.id = s.class_id where c.org_id = p_org and s.status = 'ended'),
    'attendance_pct', (select round(100.0 * count(*) filter (where present) / nullif(count(*), 0)) from att),
    'by_class', coalesce((select jsonb_agg(x order by x->>'name') from (
        select jsonb_build_object('name', c.name,
          'students', (select count(*) from public.enrollments e where e.class_id = c.id and e.status = 'approved'),
          'records', coalesce(sum(p.total), 0), 'pct', round(100.0 * coalesce(sum(p.attended), 0) / nullif(sum(p.total), 0))) x
        from public.classes c left join per_student p on p.class_id = c.id where c.org_id = p_org group by c.id, c.name) q), '[]'::jsonb),
    'weekly', coalesce((select jsonb_agg(w order by w->>'week') from (
        select jsonb_build_object('week', to_char(date_trunc('week', a.starts_at at time zone 'Africa/Nairobi'), 'YYYY-MM-DD'), 'records', count(*),
          'pct', round(100.0 * count(*) filter (where a.present) / count(*))) w
        from att a where a.starts_at >= now() - interval '8 weeks' group by date_trunc('week', a.starts_at at time zone 'Africa/Nairobi')) q), '[]'::jsonb),
    'monthly_money', coalesce((select jsonb_agg(m order by m->>'month') from (
        select jsonb_build_object('month', mth, 'collected', sum(g), 'refunded', sum(f), 'net', sum(g) - sum(f)) m from (
          select to_char(pay.paid_at at time zone 'Africa/Nairobi', 'YYYY-MM') mth, pay.amount g, 0::numeric f from public.payments pay
            where pay.org_id = p_org and pay.state in ('matched', 'refunded') and pay.paid_at >= date_trunc('month', now()) - interval '5 months'
          union all
          select to_char(rf.paid_at at time zone 'Africa/Nairobi', 'YYYY-MM'), 0, rf.amount from private.refunds rf
            where rf.org_id = p_org and rf.status = 'paid' and rf.paid_at >= date_trunc('month', now()) - interval '5 months') u group by mth) q), '[]'::jsonb),
    'at_risk', coalesce((select jsonb_agg(x) from (
        select jsonb_build_object('student', pr.full_name, 'class', c.name, 'attended', p.attended, 'total', p.total, 'pct', round(100.0 * p.attended / p.total)) x
        from per_student p join public.profiles pr on pr.id = p.student_id join public.classes c on c.id = p.class_id
        join public.enrollments e on e.class_id = p.class_id and e.student_id = p.student_id and e.status = 'approved'
        where p.total >= 3 and 100.0 * p.attended / p.total < 60 order by 100.0 * p.attended / p.total, pr.full_name limit 20) q), '[]'::jsonb)
  ) into r;
  return r;
end $$;

revoke execute on function public.rpc_school_analytics(uuid, uuid) from public, anon, authenticated;
grant execute on function public.rpc_school_analytics(uuid, uuid) to service_role;
