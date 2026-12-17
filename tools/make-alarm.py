import math, struct, wave, sys
rate=22050
bright=len(sys.argv)>2 and sys.argv[2]=="bright"
with wave.open(sys.argv[1],'wb') as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
    out=bytearray()
    for i in range(rate*24):
        t=i/rate; pulse=t%2.1
        e=0.0; sample=0.0
        if pulse<1.2:
            local=pulse%0.4
            if local<0.24:
                e=min(1,local/0.018)*math.exp(-local*3.0)*min(1,(0.24-local)/0.03)
                base=1040 if bright else 740
                sample=(math.sin(2*math.pi*base*t)+0.4*math.sin(2*math.pi*base*1.5*t)+0.18*math.sin(2*math.pi*base*2*t))*(0.62 if bright else 0.49)*e
        out+=struct.pack('<h', int(max(-1,min(1,sample))*32767))
    w.writeframes(out)
