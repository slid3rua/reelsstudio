# ReelsStudio

Windows desktop MVP: local video import, permitted YouTube downloads, Gemini highlight analysis, vertical 9:16 export and AI subtitle burn-in.

## Windows Portable build
GitHub -> Actions -> **Build ReelsStudio Windows Portable** -> Run workflow. When complete, download the artifact `ReelsStudio-Windows-Portable` and extract it. Run `ReelsStudio.exe`.

## Gemini key
Create a Gemini API key in Google AI Studio and enter it in the app. Do not commit API keys to GitHub.

## Local development
Install FFmpeg, then run `pip install -r requirements.txt` and `python app.py`.

Only download videos you own or have permission to download. Review AI-generated clips and subtitles before publishing.
