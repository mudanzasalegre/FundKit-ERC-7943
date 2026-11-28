#!/usr/bin/env python3
"""Produce a review worklist. Never automatically accept or reclassify alerts."""
import hashlib
import json
from pathlib import Path
from collections import Counter

ROOT = Path(__file__).resolve().parents[1]
REPORT = ROOT/'reports'


def main():
    current=json.loads((REPORT/'slither.json').read_text())
    old=json.loads((REPORT/'slither-triage.json').read_text())
    if current.get('success') is not True or current.get('error'):
        raise SystemExit('No successful static analysis report')
    actual={str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted((ROOT/'src').rglob('*.sol'))}
    reviewed=old['reviewed_source_sha256']
    changed=sorted(k for k in set(actual)|set(reviewed) if actual.get(k)!=reviewed.get(k))
    before={x['id']:x for x in old['findings']}
    after={x['id']:x for x in current['results']['detectors']}
    if len(after)!=len(current['results']['detectors']) or len(before)!=len(old['findings']):
        raise SystemExit('Duplicate detector identity')
    rows=[]
    for k,item in sorted(after.items()):
        files=sorted({el.get('source_mapping',{}).get('filename_relative','') for el in item.get('elements',[])})
        known=before.get(k)
        rows.append({'id':k,'check':item.get('check'),'impact':item.get('impact'),'confidence':item.get('confidence'),
                     'files':files,'changed_file':any(f in changed for f in files),
                     'status':'requires_fresh_review' if known else 'new_or_changed_identity',
                     'prior_classification':known.get('classification') if known else None,
                     'prior_rationale':known.get('rationale') if known else None,
                     'description':item.get('description')})
    result={'status':'review_required','source_sha256':actual,'changed_sources':changed,
            'current_count':len(after),'previous_count':len(before),'new_identity_count':len(set(after)-set(before)),
            'missing_identity_count':len(set(before)-set(after)), 'severity_counts':dict(Counter(x.get('impact') for x in after.values())),
            'missing_identities':sorted(set(before)-set(after)),'worklist':rows}
    (REPORT/'review-delta.json').write_text(json.dumps(result,indent=2)+'\n')
    print(f"Security worklist: {len(after)} current alerts, {len(changed)} changed sources, {result['new_identity_count']} new identities. No approval granted.")

if __name__=='__main__': main()
