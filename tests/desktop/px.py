import sys,warnings; warnings.simplefilter("ignore"); from PIL import Image
print(*[(p[3]<<24)|(p[0]<<16)|(p[1]<<8)|p[2] for p in Image.open(sys.argv[1][5:]).convert('RGBA').getdata()])
