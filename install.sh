#!/usr/bin/env bash
set -euo pipefail

# ReelsStudio project generator for GitHub Codespaces
mkdir -p .github/workflows

cat > requirements.txt <<'EOF'
PySide6>=6.7,<7
google-genai>=1.0
yt-dlp>=2025.1.0
python-dotenv>=1.0
EOF

cat > .gitignore <<'EOF'
.env
.venv/
__pycache__/
build/
dist/
*.spec
EOF

cat > .env.example <<'EOF'
GEMINI_API_KEY=
EOF

cat > app.py <<'PY'
import os, sys, re, json, shutil, subprocess, time
from pathlib import Path
from dotenv import load_dotenv
from google import genai
from google.genai import types
import yt_dlp
from PySide6.QtCore import QThread, Signal, Qt
from PySide6.QtWidgets import (QApplication,QMainWindow,QWidget,QVBoxLayout,QHBoxLayout,
 QLabel,QPushButton,QLineEdit,QFileDialog,QProgressBar,QListWidget,QPlainTextEdit,
 QMessageBox,QSpinBox,QGroupBox,QFormLayout,QComboBox)

load_dotenv()
BASE = Path(sys.executable).parent if getattr(sys,'frozen',False) else Path(__file__).parent
ROOT = Path.home()/'Videos'/'ReelsStudio'
DOWNLOADS, OUTPUT = ROOT/'downloads', ROOT/'output'
DOWNLOADS.mkdir(parents=True,exist_ok=True); OUTPUT.mkdir(parents=True,exist_ok=True)
MODEL='gemini-2.5-flash'

def binpath(name):
    p=BASE/(name+('.exe' if os.name=='nt' else ''))
    return str(p) if p.exists() else shutil.which(name)

def run(args, timeout=7200):
    p=subprocess.run(args,capture_output=True,text=True,encoding='utf-8',errors='replace',timeout=timeout)
    if p.returncode: raise RuntimeError((p.stderr or p.stdout)[-3500:])
    return p.stdout

def video_length(path):
    exe=binpath('ffprobe')
    if not exe: raise RuntimeError('Не знайдено ffprobe.')
    return float(run([exe,'-v','error','-show_entries','format=duration','-of','default=noprint_wrappers=1:nokey=1',str(path)]).strip())

def download(url):
    opts={'format':'bv*[height<=1080]+ba/b[height<=1080]','merge_output_format':'mp4',
          'outtmpl':str(DOWNLOADS/'%(title).80B.%(ext)s'),'noplaylist':True,'quiet':True}
    with yt_dlp.YoutubeDL(opts) as ydl:
        info=ydl.extract_info(url,download=True)
        p=Path(ydl.prepare_filename(info))
        for candidate in (p,p.with_suffix('.mp4')):
            if candidate.exists(): return str(candidate)
    files=sorted(DOWNLOADS.glob('*'),key=lambda x:x.stat().st_mtime,reverse=True)
    if files:return str(files[0])
    raise RuntimeError('Не вдалося знайти завантажене відео.')

def analyze(path,count,key):
    if not key: raise RuntimeError('Введи Gemini API key.')
    client=genai.Client(api_key=key); f=client.files.upload(file=path)
    for _ in range(180):
        state=str(f.state).upper()
        if 'ACTIVE' in state: break
        if 'FAILED' in state: raise RuntimeError('Gemini не обробив відео.')
        time.sleep(2); f=client.files.get(name=f.name)
    else: raise TimeoutError('Gemini не завершив обробку вчасно.')
    prompt=f'''Проаналізуй відео як монтажер Shorts/Reels/TikTok. Знайди до {count} найцікавіших завершених фрагментів: емоція, гумор, корисна думка, інтрига. Не вигадуй зміст і не обрізай речення. Поверни лише JSON: {{"clips":[{{"start":10.0,"end":35.0,"title":"Назва","reason":"Чому цікаво","subtitles":[{{"start":0.0,"end":2.0,"text":"Точні слова"}}]}}]}}. start/end — секунди оригіналу; час субтитрів — від початку фрагмента; мова субтитрів — оригінальна.'''
    r=client.models.generate_content(model=MODEL,contents=[f,prompt],config=types.GenerateContentConfig(response_mime_type='application/json',temperature=.2))
    clips=json.loads(r.text)['clips']; total=video_length(path); out=[]
    for c in clips:
        try:
            a,b=float(c['start']),float(c['end'])
            if 0<=a<b<=total and b-a>=3: out.append(c)
        except (KeyError,TypeError,ValueError): pass
    return out

def stamp(t):
    ms=max(0,round(t*1000)); h,ms=divmod(ms,3600000); m,ms=divmod(ms,60000); s,ms=divmod(ms,1000)
    return f'{h:02}:{m:02}:{s:02},{ms:03}'

def render(source,clip,quality,subs_on):
    ff=binpath('ffmpeg')
    if not ff: raise RuntimeError('FFmpeg не знайдено.')
    start,end=float(clip['start']),float(clip['end']); length=end-start
    if length<3 or length>600: raise ValueError('Некоректна довжина фрагмента.')
    w,h=(1080,1920) if quality=='1080p' else (720,1280)
    name=re.sub(r'[^\w-]+','_',clip.get('title','reel'),flags=re.UNICODE)[:60] or 'reel'
    target=OUTPUT/f'{name}.mp4'; vf=[f'scale={w}:{h}:force_original_aspect_ratio=increase',f'crop={w}:{h}']
    if subs_on and clip.get('subtitles'):
        srt=OUTPUT/f'{name}.srt'; rows=[]
        for x in clip['subtitles']:
            try:
                a=max(0,float(x['start'])); b=min(length,float(x['end'])); text=str(x['text']).replace('\n',' ').strip()
                if b>a and text: rows += [str(len(rows)//4+1),f'{stamp(a)} --> {stamp(b)}',text,'']
            except (KeyError,TypeError,ValueError): pass
        if rows:
            srt.write_text('\n'.join(rows),encoding='utf-8-sig')
            sp=srt.resolve().as_posix().replace(':',r'\:').replace("'",r"\'")
            vf.append(f"subtitles=filename='{sp}':force_style='FontName=Arial,FontSize=20,PrimaryColour=&H00FFFFFF,OutlineColour=&H00000000,BorderStyle=1,Outline=3,Alignment=2,MarginV=100'")
    enc,preset,extra='libx264','veryfast',['-crf','22']
    try:
        if 'h264_nvenc' in run([ff,'-hide_banner','-encoders']): enc,preset,extra='h264_nvenc','p4',['-cq','22','-b:v','0']
    except Exception: pass
    run([ff,'-y','-ss',str(start),'-i',str(source),'-t',str(length),'-vf',','.join(vf),'-c:v',enc,'-preset',preset,*extra,'-pix_fmt','yuv420p','-c:a','aac','-b:a','160k','-movflags','+faststart',str(target)])
    return str(target)

class Worker(QThread):
    ok=Signal(object); fail=Signal(str)
    def __init__(self,fn,*args): super().__init__(); self.fn=fn; self.args=args
    def run(self):
        try:self.ok.emit(self.fn(*self.args))
        except Exception as e:self.fail.emit(str(e))

class Window(QMainWindow):
    def __init__(self):
        super().__init__(); self.setWindowTitle('ReelsStudio'); self.resize(1000,740); self.video=None; self.clips=[]
        self.setStyleSheet('QWidget{background:#111720;color:#edf2f8;font-size:14px} QGroupBox{border:1px solid #354255;border-radius:9px;margin-top:10px;padding:10px;font-weight:bold} QLineEdit,QPlainTextEdit,QListWidget,QSpinBox,QComboBox{background:#1c2633;border:1px solid #3a485b;border-radius:6px;padding:8px;color:white} QPushButton{background:#286bd6;color:white;border:0;border-radius:7px;padding:11px;font-weight:bold} QPushButton:hover{background:#4385ed} QProgressBar{background:#273342;border:0;border-radius:5px;height:12px} QProgressBar::chunk{background:#17a875;border-radius:5px}')
        root=QWidget(); self.setCentralWidget(root); lay=QVBoxLayout(root); lay.setContentsMargins(22,18,22,18)
        head=QHBoxLayout(); logo=QLabel("REELS<span style='color:#5595ff'>STUDIO</span>"); logo.setTextFormat(Qt.RichText); logo.setStyleSheet('font-size:28px;font-weight:900'); head.addWidget(logo); head.addStretch(); self.status=QLabel('Готово'); head.addWidget(self.status); lay.addLayout(head)
        lay.addWidget(QLabel('AI-монтаж відео для Shorts, Reels та TikTok'))
        box=QGroupBox('1. Джерело відео'); v=QVBoxLayout(box); self.url=QLineEdit(); self.url.setPlaceholderText('Посилання YouTube (лише дозволений контент)'); v.addWidget(self.url)
        row=QHBoxLayout(); self.dl=QPushButton('Завантажити YouTube'); self.dl.clicked.connect(self.download_click); self.open=QPushButton('Відкрити файл'); self.open.clicked.connect(self.open_click); row.addWidget(self.dl); row.addWidget(self.open); v.addLayout(row); self.file=QLabel('Відео не вибрано'); v.addWidget(self.file); lay.addWidget(box)
        box=QGroupBox('2. AI налаштування'); form=QFormLayout(box); self.key=QLineEdit(); self.key.setEchoMode(QLineEdit.Password); self.key.setPlaceholderText('Gemini API key'); self.count=QSpinBox(); self.count.setRange(1,10); self.count.setValue(3); self.quality=QComboBox(); self.quality.addItems(['1080p','720p']); self.subs=QComboBox(); self.subs.addItems(['Субтитри увімкнено','Без субтитрів']); form.addRow('Gemini API key',self.key); form.addRow('Кількість кліпів',self.count); form.addRow('Якість',self.quality); form.addRow('Субтитри',self.subs); lay.addWidget(box)
        row=QHBoxLayout(); self.go=QPushButton('ЗНАЙТИ ЦІКАВІ МОМЕНТИ'); self.go.clicked.connect(self.analyze_click); self.export=QPushButton('ЕКСПОРТУВАТИ ВСІ'); self.export.clicked.connect(self.export_click); row.addWidget(self.go); row.addWidget(self.export); lay.addLayout(row)
        self.progress=QProgressBar(); self.progress.setValue(0); lay.addWidget(self.progress)
        box=QGroupBox('3. Знайдені фрагменти'); v=QVBoxLayout(box); self.items=QListWidget(); self.items.currentRowChanged.connect(self.show_clip); v.addWidget(self.items); self.details=QPlainTextEdit(); self.details.setReadOnly(True); self.details.setMaximumHeight(75); v.addWidget(self.details); lay.addWidget(box,2)
        box=QGroupBox('Журнал'); v=QVBoxLayout(box); self.log=QPlainTextEdit(); self.log.setReadOnly(True); self.log.setMaximumHeight(75); v.addWidget(self.log); lay.addWidget(box)
        self.write('ReelsStudio запущено. Результати: '+str(OUTPUT))
    def write(self,s):self.log.appendPlainText(str(s))
    def busy(self,b,msg='Обробка...'):
        self.status.setText(msg)
        for x in (self.dl,self.open,self.go,self.export):x.setEnabled(not b)
    def task(self,fn,callback,*args):
        self.busy(True); self.progress.setValue(0); self.worker=Worker(fn,*args); self.worker.ok.connect(callback); self.worker.fail.connect(self.error); self.worker.start()
    def error(self,s):self.busy(False,'Помилка'); self.write('ПОМИЛКА: '+s); QMessageBox.critical(self,'ReelsStudio',s)
    def download_click(self):
        if not self.url.text().strip():QMessageBox.warning(self,'YouTube','Встав посилання.'); return
        self.task(download,self.video_ready,self.url.text().strip())
    def open_click(self):
        p,_=QFileDialog.getOpenFileName(self,'Вибрати відео','','Відео (*.mp4 *.mov *.mkv *.webm *.avi)')
        if p:self.video_ready(p)
    def video_ready(self,p):self.video=str(p); self.clips=[]; self.items.clear(); self.file.setText(Path(p).name); self.busy(False,'Відео готове'); self.write('Відео: '+str(p))
    def analyze_click(self):
        if not self.video:QMessageBox.warning(self,'Відео','Спочатку вибери відео.'); return
        key=self.key.text().strip() or os.getenv('GEMINI_API_KEY','')
        if not key:QMessageBox.warning(self,'Gemini','Введи API key.'); return
        self.task(analyze,self.analysis_ready,self.video,self.count.value(),key)
    def analysis_ready(self,clips):
        self.busy(False,'Аналіз завершено'); self.clips=clips; self.items.clear()
        for i,c in enumerate(clips,1):self.items.addItem(f"{i}. {c.get('title','Reel')} ({float(c['start']):.1f}–{float(c['end']):.1f} с)")
        self.write(f'Знайдено фрагментів: {len(clips)}')
        if not clips:QMessageBox.information(self,'Gemini','Цікавих фрагментів не знайдено.')
    def show_clip(self,i):
        if 0<=i<len(self.clips):self.details.setPlainText(str(self.clips[i].get('reason',''))+'\nСубтитрів: '+str(len(self.clips[i].get('subtitles',[]))))
    def export_click(self):
        if not self.video or not self.clips:QMessageBox.warning(self,'Експорт','Спочатку виконай AI-аналіз.'); return
        self.idx=0; self.errors=[]; self.busy(True,'Експорт...'); self.progress.setValue(0); self.export_next()
    def export_next(self):
        if self.idx>=len(self.clips):
            self.busy(False,'Експорт завершено'); self.progress.setValue(100); msg=f'Результати: {OUTPUT}'
            if self.errors:msg+=f'\nПомилок: {len(self.errors)}. Перевір журнал.'
            QMessageBox.information(self,'Готово',msg); return
        self.worker=Worker(render,self.video,self.clips[self.idx],self.quality.currentText(),self.subs.currentIndex()==0); self.worker.ok.connect(self.export_done); self.worker.fail.connect(self.export_fail); self.worker.start()
    def export_done(self,p):self.write('Створено: '+p); self.idx+=1; self.progress.setValue(int(self.idx/len(self.clips)*100)); self.export_next()
    def export_fail(self,s):self.errors.append(s); self.write('Помилка експорту: '+s); self.idx+=1; self.progress.setValue(int(self.idx/len(self.clips)*100)); self.export_next()

def main():
    app=QApplication(sys.argv); app.setApplicationName('ReelsStudio'); w=Window(); w.show(); sys.exit(app.exec())
if __name__=='__main__':main()
PY

cat > .github/workflows/build-windows.yml <<'YAML'
name: Build ReelsStudio Windows Portable
on:
  workflow_dispatch:
  push:
    branches: [main, master]
    paths: ["app.py", "requirements.txt", ".github/workflows/build-windows.yml"]
permissions:
  contents: read
jobs:
  build:
    runs-on: windows-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-python@v5
        with:
          python-version: "3.11"
      - name: Install FFmpeg
        shell: pwsh
        run: choco install ffmpeg -y --no-progress
      - name: Install Python dependencies
        run: |
          python -m pip install --upgrade pip
          pip install -r requirements.txt pyinstaller
      - name: Build EXE
        run: pyinstaller --noconfirm --clean --windowed --onedir --name ReelsStudio app.py
      - name: Bundle FFmpeg
        shell: pwsh
        run: |
          Copy-Item (Get-Command ffmpeg.exe).Source dist/ReelsStudio/ffmpeg.exe
          Copy-Item (Get-Command ffprobe.exe).Source dist/ReelsStudio/ffprobe.exe
      - name: Package portable ZIP
        shell: pwsh
        run: Compress-Archive -Path dist/ReelsStudio/* -DestinationPath ReelsStudio-Windows-Portable.zip
      - uses: actions/upload-artifact@v4
        with:
          name: ReelsStudio-Windows-Portable
          path: ReelsStudio-Windows-Portable.zip
          retention-days: 30
YAML

cat > README.md <<'EOF'
# ReelsStudio

Windows desktop MVP: local video import, permitted YouTube downloads, Gemini highlight analysis, vertical 9:16 export and AI subtitle burn-in.

## Windows Portable build
GitHub -> Actions -> **Build ReelsStudio Windows Portable** -> Run workflow. When complete, download the artifact `ReelsStudio-Windows-Portable` and extract it. Run `ReelsStudio.exe`.

## Gemini key
Create a Gemini API key in Google AI Studio and enter it in the app. Do not commit API keys to GitHub.

## Local development
Install FFmpeg, then run `pip install -r requirements.txt` and `python app.py`.

Only download videos you own or have permission to download. Review AI-generated clips and subtitles before publishing.
EOF

echo "Project files created."
git add app.py requirements.txt .gitignore .env.example README.md .github/workflows/build-windows.yml
if ! git diff --cached --quiet; then
  git config user.name "ReelsStudio Builder"
  git config user.email "reelsstudio-builder@users.noreply.github.com"
  git commit -m "Create ReelsStudio desktop app and Windows build"
fi
if git remote get-url origin >/dev/null 2>&1; then
  git push -u origin "$(git branch --show-current)"
  echo "Pushed to GitHub. Open Actions and run Build ReelsStudio Windows Portable."
else
  echo "No origin remote configured. Files are committed locally. Add your GitHub remote, then run: git push -u origin HEAD"
fi
