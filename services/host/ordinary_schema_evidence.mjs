// Reviewed exact ordinary AxisStore schema fingerprints, shared by the
// independent portable read-only admission and the v11 migration preflight.
// No schema preparation, filesystem or authority is conferred by a hash.
import { createHash } from 'node:crypto';
export const ORDINARY_AXIS_SCHEMAS=Object.freeze({
  2:Object.freeze({count:27,sha:'a4966e3137b3a78cda7c63d99237b50ebcfff0584775dc9b103f03cbc9d7985c'}),
  3:Object.freeze({count:31,sha:'0ef2501259424615ef9a18c73895a2c6ef73deaff5372b34b30a521bb012895e'})
});
export function schemaEvidence(db){
  const rows=db.prepare('SELECT type,name,tbl_name,sql FROM sqlite_schema ORDER BY type,name LIMIT 128').all()
    .map(row=>[row.type,row.name,row.tbl_name,row.sql]);
  return Object.freeze({count:rows.length,sha:createHash('sha256').update(JSON.stringify(rows)).digest('hex')});
}
