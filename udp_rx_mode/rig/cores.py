import sys
a=sys.argv[1].split(); b=sys.argv[2].split(); dt=float(b[1])-float(a[1])
print('%.3f cores over %.1f s' % ((int(b[0])-int(a[0]))/100.0/dt, dt))
