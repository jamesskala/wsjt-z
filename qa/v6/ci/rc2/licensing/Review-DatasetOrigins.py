#!/usr/bin/env python3
"""Match the installed RC2 datasets to public producer evidence, not a build.
No installer, raw callsign records, downloaded archives, or full data files
are placed in the output; only hash/aggregate/notice evidence.
"""
import csv, datetime as dt, hashlib, html.parser, io, os, re, sqlite3, subprocess, sys, tempfile, zipfile
from pathlib import Path, PurePosixPath

HERE=Path(__file__).resolve().parent
PIN="47141a2b82b5c774e961e3b4f5dcf3db8ef933f2"
JTDX_SHA="5bf0661bf59fe6e015d4562c31a14f643bdeaae0b3c0b5a6587feccf4888dd5d"
JTDX_URLS=[
    "https://downloads.sourceforge.net/project/jtdx/ALLCALL7_20251217_rc160.zip",
    "https://master.dl.sourceforge.net/project/jtdx/ALLCALL7_20251217_rc160.zip",
    "https://sourceforge.net/projects/jtdx/files/ALLCALL7_20251217_rc160.zip/download",
]
CTY_URLS=[
    "https://www.country-files.com/bigcty/download/2026/bigcty-20260803.zip",
    "https://country-files.com/bigcty/download/2026/bigcty-20260803.zip",
]
NASA_URL="https://eclipse.gsfc.nasa.gov/SEdecade/SEdecade2021.html"
MAX=15*1024*1024
VALID_STATES=set("AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC PR VI GU AS MP AA AE AP".split())
FILES={"ALLCALL7.TXT","cty.dat","cty.dat_copyright.txt","eclipse.txt","contrib/Ephemeris/JPLEPH","USState.db"}

def require(ok,msg):
    if not ok: raise RuntimeError(msg)
def sha(data):return hashlib.sha256(data).hexdigest()
def nl(data):return data.replace(b"\r\n",b"\n").replace(b"\r",b"\n")
def match(a,b):
    return "EXACT_BYTES" if a==b else ("LINE_ENDINGS_ONLY" if nl(a)==nl(b) else "DIFFERENT_BYTES")
def git(repo,*args):
    return subprocess.check_output(["git","--git-dir="+str(repo),"-c","core.hooksPath=/dev/null",*args],timeout=180)
def tsv(out,rows,cols):
    with out.open("w",encoding="utf-8",newline="") as f:
        w=csv.DictWriter(f,cols,delimiter="\t",lineterminator="\n");w.writeheader();w.writerows(rows)

def download(urls,tmp,name,expected=None,zip_required=False):
    f=tmp/name;fail=[]
    for url in urls:
        try:
            p=subprocess.run(["curl","--fail","--silent","--show-error","--location","--proto","=https","--proto-redir","=https","--connect-timeout","15","--max-time","60","--max-filesize",str(MAX),"-o",str(f),url],capture_output=True,timeout=70)
            require(p.returncode==0 and f.is_file(),"HTTP download failed")
            require(f.stat().st_size<=MAX,"Size limit")
            data=f.read_bytes();h=sha(data)
            if expected:require(h==expected,"Publisher checksum mismatch")
            if zip_required:require(zipfile.is_zipfile(f),"Not ZIP")
            return data,url,h
        except Exception as e:
            fail.append(url+" ["+str(e).splitlines()[0][:100]+"]");f.unlink(missing_ok=True)
    raise RuntimeError("; ".join(fail))

def members(data):
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        records=[]
        entries=[x for x in z.infolist() if not x.is_dir()]
        require(len(entries)<=200 and sum(x.file_size for x in entries)<=MAX*2,"Archive size/entry limit")
        for x in entries:
            if x.is_dir():continue
            p=PurePosixPath(x.filename)
            require(not p.is_absolute() and ".." not in p.parts and "\\" not in x.filename,"Unsafe ZIP member")
            require(x.file_size<=MAX and not any(ord(c)<32 for c in x.filename),"Unexpected ZIP member")
            records.append((x.filename,z.read(x)))
        require(len(records)<=200 and sum(len(d) for _,d in records)<=MAX*2,"Archive size/entry limit")
        require(len({n for n,_ in records})==len(records),"Duplicate archive member")
        return records

def zip_review(component,records,filename,ref_bytes,url,archive_digest,out):
    found=[(n,d) for n,d in records if PurePosixPath(n).name.lower()==filename.lower()]
    require(len(found)==1,"Unique publisher dataset member not found")
    name,d=found[0];state=match(ref_bytes,d)
    notices=[]
    for n,content in records:
        if re.fullmatch(r"(?:licen[cs]e|copyright|copying|notice)(?:[_. -].*)?",PurePosixPath(n).name,re.I) and len(content)<=100000 and b"\x00" not in content:
            # These are explicitly published notice texts, not dataset entries.
            path=out/(component+"-publisher-notice-"+str(len(notices)+1)+".txt")
            path.write_bytes(content)
            notices.append(dict(Component=component,ArchiveMember=n,SHA256=sha(content),Bytes=len(content),SavedNotice=path.name))
    return dict(Component=component,PublisherURL=url,ArchiveSHA256=archive_digest,Member=name,PublisherMemberSHA256=sha(d),InheritedSHA256=sha(ref_bytes),Match=state,NoticeCount=len(notices),Notes="Publisher file origin comparison; license scope requires separate review."),notices

class Text(html.parser.HTMLParser):
    def __init__(self):super().__init__();self.parts=[]
    def handle_data(self,data):self.parts.append(data)

def nasa_times(doc):
    p=Text();p.feed(doc.decode("utf-8","replace"));s=" ".join(p.parts)
    result=set()
    for date,time in re.findall(r"\b(20\d\d\s+[A-Z][a-z]{2}\s+\d{1,2})\s+(\d{2}:\d{2}:\d{2})\b",s):
        try:result.add(dt.datetime.strptime(" ".join(date.split())+" "+time,"%Y %b %d %H:%M:%S").strftime("%Y-%m-%dT%H:%M:%S")+"Z")
        except ValueError:continue
    return result

def eclipse_check(blob,doc):
    lines=blob.decode("utf-8-sig").splitlines()
    sep=next(i for i,l in enumerate(lines) if l.startswith("# From ") and "SEdecade2021" in l)
    local={l.strip() for l in lines[sep+1:] if re.fullmatch(r"20\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ",l.strip())}
    test={l.strip() for l in lines[:sep] if re.fullmatch(r"20\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ",l.strip())}
    official=nasa_times(doc)
    require(local and official,"No recognized NASA or inherited data rows")
    return len(local),len(local&official),len(test)

def state_check(blob,tmp):
    f=tmp/"states.db";f.write_bytes(blob)
    db=sqlite3.connect(f.as_uri()+"?mode=ro&immutable=1",uri=True)
    try:
        db.execute("PRAGMA trusted_schema=OFF");db.execute("PRAGMA query_only=ON")
        table=db.execute("SELECT type,name FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name").fetchall()
        require(table==[("table","USState"),("index","idx_call")],"Unexpected schema objects")
        cols=db.execute("PRAGMA table_info(USState)").fetchall()
        require([(x[1],x[2].upper()) for x in cols]==[("call","TEXT"),("state","TEXT")],"Unexpected data fields")
        count,distinct=db.execute("SELECT count(*),count(DISTINCT call) FROM USState").fetchone()
        bad=db.execute("SELECT count(*) FROM USState WHERE call IS NULL OR call='' OR state IS NULL OR state NOT IN ("+",".join("?" for _ in VALID_STATES)+")",tuple(sorted(VALID_STATES))).fetchone()[0]
        require(db.execute("PRAGMA integrity_check").fetchone()==("ok",),"Database integrity error")
        return dict(Component="USState.db",Columns="call TEXT; state TEXT",Rows=count,UniqueCalls=distinct,InvalidRows=bad,Integrity="ok",Status="TWO_FIELD_AGGREGATE_VERIFIED" if count==distinct and bad==0 else "REVIEW")
    finally:db.close()

def eph_check(blob,repo,out):
    titles=[]
    for i in range(0,252,84):
        text=blob[i:i+84].decode("ascii","replace").strip(" \x00")
        if text and all(32<=ord(c)<127 for c in text):titles.append(text)
    # Capture only scientific binary header titles and names of pinned companion files.
    tree=git(repo,"ls-tree","-r","--name-only",PIN,"contrib/Ephemeris").decode("utf-8","replace").splitlines()
    (out/"ephemeris-header-and-companion-files.txt").write_text("JPLEPH SHA256 "+sha(blob)+"\nBytes "+str(len(blob))+"\nHeader titles:\n"+"\n".join(titles)+"\nPinned companion files:\n"+"\n".join(tree)+"\n",encoding="utf-8")
    return "; ".join(titles)

def review(out):
    with (HERE/"dataset-lock.tsv").open(newline="",encoding="utf-8") as f:lock=list(csv.DictReader(f,delimiter="\t"))
    require(len(lock)==6 and {r["SourcePath"] for r in lock}==FILES,"Wrong dataset lock")
    repo=Path(os.environ["GITHUB_WORKSPACE"])/".git"
    require(git(repo,"rev-parse",PIN+"^{commit}").decode().strip()==PIN,"Pinned application absent")
    blobs={};rows=[];notices=[];errors=[]
    for r in lock:
        name=r["SourcePath"];data=git(repo,"show",PIN+":"+name)
        require(r["Commit"]==PIN and r["ExpectedSHA256"]==r["ActualSHA256"]==sha(data),"Locked inherited source changed: "+name)
        blobs[name]=data
    with tempfile.TemporaryDirectory(prefix="wsjtz-data-evidence-") as t:
        tmp=Path(t)
        for comp,file,urls,expected in (("JTDX","ALLCALL7.TXT",JTDX_URLS,JTDX_SHA),("CTY","cty.dat",CTY_URLS,None)):
            try:
                data,url,d=download(urls,tmp,comp+".zip",expected,True)
                rec=members(data)
                row,ns=zip_review(comp,rec,file,blobs[file],url,d,out)
                rows.append(row);notices.extend(ns)
                if comp=="CTY":
                    versions=sorted(set(re.findall(rb"\bVER20\d{6}\b",blobs[file])))
                    row["Notes"]+=" Inherited version marker: "+", ".join(x.decode() for x in versions)
            except Exception as e:errors.append(dict(Component=comp,Issue=str(e)[:1500]))
        try:
            html_data,url,d=download([NASA_URL],tmp,"nasa.html")
            total,matched,test=eclipse_check(blobs["eclipse.txt"],html_data)
            rows.append(dict(Component="NASA eclipse",PublisherURL=url,ArchiveSHA256=d,Member="Solar eclipse table TD of greatest eclipse",PublisherMemberSHA256="",InheritedSHA256=sha(blobs["eclipse.txt"]),Match="ALL_NASA_ROWS_MATCH" if total==matched else "PARTIAL_MATCH",NoticeCount=0,Notes=f"{matched}/{total} NASA-attributed timestamps matched; {test} explicitly labeled test timestamps not treated as NASA data. TD values are labeled Z (UTC) in inherited file; log separate potential correctness issue, do not change in licensing review."))
        except Exception as e:errors.append(dict(Component="NASA eclipse",Issue=str(e)[:1500]))
        try:
            state=state_check(blobs["USState.db"],tmp)
            tsv(out/"usstate-aggregate.tsv",[state],["Component","Columns","Rows","UniqueCalls","InvalidRows","Integrity","Status"])
        except Exception as e:errors.append(dict(Component="USState.db",Issue=str(e)[:500]))
        try:eph_check(blobs["contrib/Ephemeris/JPLEPH"],repo,out)
        except Exception as e:errors.append(dict(Component="JPLEPH",Issue=str(e)[:500]))
    tsv(out/"publisher-comparisons.tsv",rows,["Component","PublisherURL","ArchiveSHA256","Member","PublisherMemberSHA256","InheritedSHA256","Match","NoticeCount","Notes"])
    tsv(out/"publisher-notices.tsv",notices,["Component","ArchiveMember","SHA256","Bytes","SavedNotice"])
    tsv(out/"review-gaps.tsv",errors,["Component","Issue"])
    print("Inherited file hashes verified: 6/6; producer comparisons:",len(rows),"; evidence collection gaps:",len(errors),flush=True)
    for r in rows:print(r["Component"],r["Match"],r["Notes"],flush=True)
    for r in errors:print(r["Component"],"OPEN",r["Issue"],flush=True)
    (out/"RESULT.txt").write_text(f"Inherited source hashes: 6/6\nPublisher comparisons: {len(rows)}/3\nCollection gaps: {len(errors)}\nRELEASE HOLD: results are origin evidence, not legal clearance.\n",encoding="utf-8")
    # Gaps from external download failures remain explicit in the report, not passed.
    if errors or any(r["Match"] not in ("EXACT_BYTES","LINE_ENDINGS_ONLY","ALL_NASA_ROWS_MATCH") for r in rows):raise SystemExit(2)

def selftest():
    require(match(b"a\r\n",b"a\n")=="LINE_ENDINGS_ONLY" and match(b"a",b"b")=="DIFFERENT_BYTES" and match(b"a",b"a")=="EXACT_BYTES","Byte comparison")
    fixture=b"<tr><td>2024 Apr 08</td><td>18:18:29</td></tr>"
    require(eclipse_check(b"# test\n2023-01-01T00:00:00Z\n# From https://eclipse.gsfc.nasa.gov/SEdecade/SEdecade2021.html\n2024-04-08T18:18:29Z\n",fixture)==(1,1,1),"NASA time fixture")
    with tempfile.TemporaryDirectory() as t:
        tmp=Path(t);f=tmp/"fixture.db";db=sqlite3.connect(f)
        db.executescript("CREATE TABLE USState (call TEXT, state TEXT); CREATE INDEX idx_call ON USState(call); INSERT INTO USState VALUES('FIXTURE','KY');")
        db.close()
        require(state_check(f.read_bytes(),tmp)["Rows"]==1,"SQLite aggregate fixture")
    print("PASS: exact/normalized/mismatch distinction, NASA parser and SQLite aggregate synthetic fixtures")

if __name__=="__main__":
    require(len(sys.argv)==2,"Usage: Review-DatasetOrigins.py OUTPUT | --validate-only")
    if sys.argv[1]=="--validate-only":selftest()
    else:
        require((os.environ.get("GITHUB_ACTIONS"),os.environ.get("GITHUB_REPOSITORY"),os.environ.get("GITHUB_REF"))==("true","jamesskala/wsjt-z","refs/heads/compliance/rc2-dataset-review"),"Isolated source review branch only")
        out=Path(sys.argv[1]);out.mkdir(parents=True,exist_ok=True)
        require(not any(out.iterdir()),"Review output not empty")
        review(out)
