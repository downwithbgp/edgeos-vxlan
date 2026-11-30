import glob, os, re, statistics
for f in sorted(glob.glob('/tmp/reasonix-session-tmp-2361372741/b4/latency/*.ping')):
    txt=open(f,errors='replace').read()
    times=[float(x) for x in re.findall(r'time=([\d.]+) ms',txt)]
    m=re.search(r'(\d+) packets transmitted, (\d+) received',txt)
    tx=int(m.group(1)) if m else 0; rx=int(m.group(2)) if m else 0
    if times:
        times.sort()
        p95=times[int(0.95*(len(times)-1))]; p99=times[int(0.99*(len(times)-1))]
        print(os.path.basename(f), 'tx=%d rx=%d loss=%.1f%%'%(tx,rx,100*(tx-rx)/tx if tx else 0),
              'min=%.3f med=%.3f p95=%.3f p99=%.3f max=%.3f'%(times[0],statistics.median(times),p95,p99,times[-1]))
    else:
        print(os.path.basename(f),'no replies','tx=%d rx=%d'%(tx,rx))
