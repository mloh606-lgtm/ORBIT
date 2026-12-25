DO $$ DECLARE g record; d uuid:=gen_random_uuid(); r uuid:=gen_random_uuid(); BEGIN
SELECT m.subsidiary_id sid,m.member_slot sl,i.people_id pid,i.auth_user_id uid,i.email INTO STRICT g FROM orbit_tenant_internal.memberships m JOIN orbit_tenant_internal.identities i USING(email) JOIN orbit_tenant_internal.subsidiaries s ON s.id=m.subsidiary_id WHERE s.status='active' AND m.active AND m.persona='admin' AND i.auth_user_id IS NOT NULL AND m.member_slot IS NOT NULL LIMIT 1;
PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',g.uid,'email',g.email,'role','authenticated')::text,true);
INSERT INTO orbit_tenant_internal.document_uploads(id,subsidiary_id,document_id,uploader,slot,object_path,title,filename,size_bytes,notes,version_no,expires_at,visibility) VALUES(d,g.sid,d,g.uid,g.sl,g.sid::text||'/'||d::text||'/test.pdf','Test','test.pdf',1,'',1,now()+interval '1 hour','Team');
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.document_uploads WHERE id=d AND uploader_people_id=g.pid) THEN RAISE EXCEPTION 'Document binding failed'; END IF;
INSERT INTO orbit_tenant_internal.intray_requests(subsidiary_id,id,title,description,status,created_by,created_at,updated_at,version,category,assigned_slot) VALUES(g.sid,r,'Test','Test','In-tray',g.uid,now(),now(),1,'General',g.sl);
IF NOT EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests WHERE id=r AND assigned_people_id=g.pid) THEN RAISE EXCEPTION 'Intray binding failed'; END IF;
UPDATE orbit_tenant_internal.intray_requests SET assigned_slot=NULL WHERE id=r;
IF EXISTS(SELECT 1 FROM orbit_tenant_internal.intray_requests WHERE id=r AND assigned_people_id IS NOT NULL) THEN RAISE EXCEPTION 'Unassignment failed'; END IF;
END $$; SELECT 'passed' operational_binding;