-- Mirror physical archive verification for ticket display; no digital delivery implied.
BEGIN;
ALTER TABLE public.preparation_tickets ADD COLUMN physical_checked_at timestamptz;
UPDATE public.preparation_tickets t SET physical_checked_at=a.created_at FROM public.physical_ticket_checks c JOIN public.physical_ticket_audits a ON (a.org_id,a.branch_id,a.id)=(c.org_id,c.branch_id,c.audit_id) WHERE (t.org_id,t.branch_id,t.id)=(c.org_id,c.branch_id,c.ticket_id);
CREATE FUNCTION chegelato_private.mark_physical_ticket() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 UPDATE public.preparation_tickets SET physical_checked_at=clock_timestamp() WHERE (org_id,branch_id,id)=(NEW.org_id,NEW.branch_id,NEW.ticket_id);
 RETURN NEW;
END $$;
CREATE TRIGGER mark_physical_ticket AFTER INSERT ON public.physical_ticket_checks FOR EACH ROW EXECUTE FUNCTION chegelato_private.mark_physical_ticket();
REVOKE ALL ON FUNCTION chegelato_private.mark_physical_ticket() FROM PUBLIC,chegelato_reader;
COMMIT;
