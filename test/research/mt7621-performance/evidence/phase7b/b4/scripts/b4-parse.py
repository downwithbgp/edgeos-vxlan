import csv, json, os, re, sys
D=sys.argv[1] if len(sys.argv)>1 else '/tmp/reasonix-session-tmp-2361372741/b4/block1'

def parse_monitor(path):
    samples=[]; cur=None
    for line in open(path, errors='replace'):
        line=line.rstrip('\n')
        if line.startswith('T '):
            if cur: samples.append(cur)
            cur={'T':int(line.split()[1]),'cpu':{},'net_rx':None,'softnet':[],'dev':{}}
        elif cur is not None:
            if re.match(r'^cpu\d*\s',line):
                p=line.split()
                if len(p)>=9: cur['cpu'][p[0]]=[int(x) for x in p[1:9]]
            elif line.lstrip().startswith('NET_RX:'):
                cur['net_rx']=[int(x) for x in line.split(':',1)[1].split()]
            elif re.match(r'^[0-9a-fA-F]{8} ',line):
                cur['softnet'].append([int(x,16) for x in line.split()])
            elif 'MemAvailable:' in line:
                cur['mem']=int(re.search(r'(\d+)',line).group(1))
            else:
                m=re.match(r'\s*([A-Za-z0-9_.@-]+):\s+(.*)$',line)
                if m and '|' not in line:
                    f=m.group(2).split()
                    if len(f)>=16: cur['dev'][m.group(1)]=[int(x) for x in f[:16]]
    if cur: samples.append(cur)
    return samples

def busy(rows):
    rows=[r for r in rows if r]
    if len(rows)<2: return None
    total=sum(rows[-1])-sum(rows[0]); idle=(rows[-1][3]-rows[0][3])+(rows[-1][4]-rows[0][4])
    return round(100.0*(total-idle)/total,1) if total>0 else None

def mon(samples,st,en):
    win=[s for s in samples if st-1<=s['T']<=en+1]
    if len(win)<2: return {}
    o={}
    for k in ('cpu','cpu0','cpu1','cpu2','cpu3'):
        o[k]=busy([s['cpu'].get(k) for s in win if k in s['cpu']])
    rx=[s['net_rx'] for s in win if s['net_rx']]
    o['net_rx']=sum(rx[-1])-sum(rx[0]) if len(rx)>=2 else None
    sn=[s['softnet'] for s in win if s['softnet']]
    if len(sn)>=2:
        n=min(len(sn[0]),len(sn[-1]))
        o['softnet_drop']=sum(sn[-1][i][1]-sn[0][i][1] for i in range(n))
        o['softnet_squeeze']=sum(sn[-1][i][2]-sn[0][i][2] for i in range(n))
    mem=[s['mem'] for s in win if 'mem' in s]
    o['mem_min']=min(mem) if mem else None
    for name in ('eth1','itf0','switch0.65'):
        rows=[s['dev'].get(name) for s in win if name in s['dev']]
        if len(rows)>=2:
            o[name+'_rx']=rows[-1][1]-rows[0][1]; o[name+'_tx']=rows[-1][9]-rows[0][9]
            o[name+'_rxdrop']=rows[-1][3]-rows[0][3]
    return o

def counters(path):
    d={}
    if not os.path.exists(path): return d
    for line in open(path):
        p=line.split()
        if len(p)>=7: d[p[0]]=[int(x) for x in p[1:7]]
    return d

def delta(a,b,dev):
    if dev in a and dev in b:
        return [b[dev][i]-a[dev][i] for i in range(6)]
    return None

def jparse(paths):
    out={}
    for key,path in paths.items():
        if not os.path.exists(path): continue
        try: d=json.load(open(path))
        except Exception: continue
        e=d['end']; c=e.get('cpu_utilization_percent',{})
        if 'sum_sent' in e and e.get('sum_sent',{}).get('jitter_ms') is not None:
            s=e['sum_sent']; r=e['sum_received']
            # UDP: sendmmsg/pacing reports bytes; packets in sum_received are not reliable.
            sent_bps=s['bits_per_second']; recv_bps=r['bits_per_second']
            sent_secs=s.get('seconds') or 1.0; recv_secs=r.get('seconds') or 1.0
            recv_pkts=r.get('bytes',0)/1400.0 if r.get('bytes') else None
            out[key]={'sent_bps':sent_bps,'recv_bps':recv_bps,
                      'sent_pkts':s.get('packets'),'recv_pkts':recv_pkts,
                      'sent_pps':s.get('packets',0)/sent_secs if s.get('packets') else None,
                      'recv_pps':recv_pkts/recv_secs if recv_pkts else None,
                      'loss':100.0*(1.0-recv_bps/sent_bps) if sent_bps else None,
                      'retrans':None,
                      'host_cpu':c.get('host_total'),'remote_cpu':c.get('remote_total')}
        elif 'sum_sent' in e:
            s=e['sum_sent']; r=e['sum_received']
            out[key]={'sent_bps':s['bits_per_second'],'recv_bps':r['bits_per_second'],
                      'sent_pkts':s.get('packets'),'recv_pkts':r.get('packets'),
                      'sent_pps':None,'recv_pps':None,
                      'loss':None,'retrans':s.get('retransmits'),
                      'host_cpu':c.get('host_total'),'remote_cpu':c.get('remote_total')}
        elif 'sum' in e:
            s=e['sum']; lost=s.get('lost_packets',0); pkts=s.get('packets',0)
            recv=pkts-lost
            out[key]={'sent_bps':s['bits_per_second'],
                      'recv_bps':s['bits_per_second']*recv/pkts if pkts else None,
                      'sent_pkts':pkts,'recv_pkts':recv,
                      'sent_pps':pkts/(s.get('seconds') or 1.0),
                      'recv_pps':recv/(s.get('seconds') or 1.0),
                      'loss':100.0*lost/pkts if pkts else None,
                      'retrans':None,
                      'host_cpu':c.get('host_total'),'remote_cpu':c.get('remote_total')}
    return out

samples=parse_monitor(os.path.join(D,'monitor.txt'))
rows=[]
for r in csv.DictReader(open(os.path.join(D,'manifest.csv'))):
    case=r['case']; st=int(r['start']); en=int(r['end'])
    json_paths={'1':os.path.join(D,case+'.json')}
    if r['client']=='parallel':
        json_paths={'1':os.path.join(D,case+'-1.json'),'2':os.path.join(D,case+'-2.json')}
    js=jparse(json_paths)
    a=counters(os.path.join(D,case+'.erx-ns.before')); b=counters(os.path.join(D,case+'.erx-ns.after'))
    pa=counters(os.path.join(D,case+'.erx-phys.before')); pb=counters(os.path.join(D,case+'.erx-phys.after'))
    ha=counters(os.path.join(D,case+'.a.before')); hb=counters(os.path.join(D,case+'.a.after'))
    ga=counters(os.path.join(D,case+'.b.before')); gb=counters(os.path.join(D,case+'.b.after'))
    m=mon(samples,st,en)
    row={'case':case,'client':r['client'],'server':r['server'],'proto':r['proto'],
         'size':r['size'],'rate':r['rate'],'flows':r['flows'],'dur':en-st,'rc':r['rc']}
    for k in ('1','2'):
        if k in js:
            j=js[k]; p='' if k=='1' else k+'_'
            row[p+'sent_mbps']=round(j['sent_bps']/1e6,2) if j['sent_bps'] else None
            row[p+'recv_mbps']=round(j['recv_bps']/1e6,2) if j['recv_bps'] else None
            row[p+'sent_pps']=round(j.get('sent_pps'),0) if j.get('sent_pps') else (round(j['sent_pkts']/(en-st),0) if j['sent_pkts'] and en>st else None)
            row[p+'recv_pps']=round(j.get('recv_pps'),0) if j.get('recv_pps') else (round(j['recv_pkts']/(en-st),0) if j['recv_pkts'] and en>st else None)
            row[p+'loss_pct']=round(j['loss'],2) if j['loss'] is not None else None
            row[p+'retrans']=j['retrans']
            row[p+'host_cpu']=round(j['host_cpu'],1) if j['host_cpu'] else None
            row[p+'remote_cpu']=round(j['remote_cpu'],1) if j['remote_cpu'] else None
    for k in ('cpu','cpu0','cpu1','cpu2','cpu3','net_rx','softnet_drop','softnet_squeeze','mem_min'):
        row['erx_'+k]=m.get(k)
    for name in ('eth1','itf0','switch0.65'):
        row[name+'_rx']=m.get(name+'_rx'); row[name+'_tx']=m.get(name+'_tx')
    for dev in ('vxe7','mv7','tne7','tne7-p','bre7'):
        d=delta(a,b,dev)
        if d: row[dev+'_rx']=d[0]; row[dev+'_tx']=d[1]; row[dev+'_rxdrop']=d[4]
    for dev in ('eth1','itf0','switch0.65'):
        d=delta(pa,pb,dev)
        if d: row[dev+'_rx2']=d[0]; row[dev+'_tx2']=d[1]; row[dev+'_rxdrop2']=d[4]
    for dev,pre in (('vxe7r','a_'),('mva7','a_'),('tnr7','a_'),('tnr7-p','a_')):
        d=delta(ha,hb,dev)
        if d: row[pre+dev+'_rx']=d[0]; row[pre+dev+'_tx']=d[1]
    for dev,pre in (('vxe7r','b_'),('mvb7','b_'),('tnr7','b_'),('tnr7-p','b_')):
        d=delta(ga,gb,dev)
        if d: row[pre+dev+'_rx']=d[0]; row[pre+dev+'_tx']=d[1]
    rows.append(row)

cols=['case','client','server','proto','size','rate','flows','dur','rc',
      'sent_mbps','recv_mbps','sent_pps','recv_pps','loss_pct','retrans','host_cpu','remote_cpu',
      '2_sent_mbps','2_recv_mbps','2_sent_pps','2_recv_pps','2_loss_pct','2_retrans','2_host_cpu','2_remote_cpu',
      'erx_cpu','erx_cpu0','erx_cpu1','erx_cpu2','erx_cpu3','erx_net_rx','erx_softnet_drop','erx_softnet_squeeze','erx_mem_min',
      'eth1_rx','eth1_tx','itf0_rx','itf0_tx','switch0.65_rx','switch0.65_tx',
      'vxe7_rx','vxe7_tx','vxe7_rxdrop','mv7_rx','mv7_tx','tne7_rx','tne7_tx','bre7_rx','bre7_tx',
      'a_vxe7r_rx','a_vxe7r_tx','a_mva7_rx','a_mva7_tx','a_tnr7_rx','a_tnr7_tx',
      'b_vxe7r_rx','b_vxe7r_tx','b_mvb7_rx','b_mvb7_tx','b_tnr7_rx','b_tnr7_tx']
with open(os.path.join(D,'summary.csv'),'w',newline='') as f:
    w=csv.DictWriter(f,fieldnames=cols,extrasaction='ignore'); w.writeheader()
    for row in rows: w.writerow(row)
for row in rows:
    print(','.join(str(row.get(c,'')) for c in cols[:18]))
