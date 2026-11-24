import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/io.dart';
import 'package:dmx/core/services/tls_spki_pinning.dart';
import 'package:dmx/core/services/xdm_backend_client.dart';
import 'package:dmx/core/services/xdm_backend_exceptions.dart';
import 'package:dmx/features/settings/provider/settings_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

// Deterministic test PKI generated for localhost / 127.0.0.1 / backend.test:
// - leaf1 and leaf2 share the exact same RSA public key (SPKI) but have
//   different serial numbers and validity periods (leaf cert rotation).
// - leaf3 is signed by the same Root CA but has a different RSA keypair
//   (wrong SPKI).
// - selfSigned is self-signed using leaf1's keypair (same SPKI, untrusted CA).
const _caPem = '''
-----BEGIN CERTIFICATE-----
MIIDCDCCAfCgAwIBAgIUSTQd1FSJWkt66j2UOvwNRdHvXI4wDQYJKoZIhvcNAQEL
BQAwGzEZMBcGA1UEAwwQRE1YIFRlc3QgUm9vdCBDQTAgFw0yNjExMjQxNjE3MDBa
GA8yMTI2MTAzMTE2MTcwMFowGzEZMBcGA1UEAwwQRE1YIFRlc3QgUm9vdCBDQTCC
ASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBANtx6otwzmGF7AToDvR3JQOH
RJagA3NB4X7HPQ6IHeuYNqyt86iEoA3zgIkoGdLEgVwH2wHEtyr3yqZ/tURCP3pF
KwYqd84jjjiNwq4+MLZdF8NcqMwgZhz+KeOTV3Osr4Nx44AAkxep0IC7rk4ODMEn
ktq4ZJuRgpHP2BGhr/cWYOMxfsGUg90OoiSo1MhFsc+XNXz0nVdCCDw5QQEsAxX/
vGUJzofuwZb5RfSFqQM2m3V8nkug8Fm7NYOlCFXAmF9JbA81rmVbIEboMge/kuiQ
E8/4Hzmz76MOzAndt/vlZne27JArexK4iLx/3N3jb/ilo0a4bnMOwbazBX8wKQ0C
AwEAAaNCMEAwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0O
BBYEFKLBnKPRcF3PYssH89P170RKfT0cMA0GCSqGSIb3DQEBCwUAA4IBAQB0fsnw
l3RBNoMDuIywVpxnN2WnFbwRhhthio+CQIguEDhx9eAxrldP9pinjJ58EJ/fYt9D
UDbcalsZNC0q7fXJEu6AC77cX9Wc4MgFRsOS6Hg9tDAEu5nR5bOlAj2DAMPZU35Z
Z4zOKOgXXl1GjTL5IQSuT+AlyWYYw+PknWt6nmO2REF7hA1ISEIkcAv5OBAIieXB
UU+esMU6irHm7mtUe+1DegLDZkJAAa1xn3btoWsv2OuCjm70kQ/jCefpTBpKDgUk
YhYqoP5vDgp1aQicCLenwTlWqX5qiTVahzH1QP0Tv+OsEFIOTLsVgnB6aYJ8JoUQ
iN6mnEp6HLqi9T5R
-----END CERTIFICATE-----
''';

const _leaf1KeyPem = '''
-----BEGIN PRIVATE KEY-----
MIIEvgIBADANBgkqhkiG9w0BAQEFAASCBKgwggSkAgEAAoIBAQC4lUHbUgUah5OG
6qHJCA2UwlWfXc/qBuJvixvsciOXpb2L5KlBJVioOrCin2S0Drg/dhm7KB4qhGFu
kEQeCOJ+Fqh1zLVOLr/wg6Kk2pAjlkiWSjWrPWUIR7MpFKGsg9Jr9o34CDXmrJvj
v2yQ91qvCXRYi3OaTXF560RT2ElEH31HOMd2Pu0z+deVztKIWjlJOjclbn4srsiE
a86nhS0YAAnkPVNQ4qbSJTx1uDm8pU4dcEHpGgc33ZVZw0M3PdeCQknEBNsUutEP
swukxoq6rGn3qVXvlrMirIA7Lt3t2f4+k8ttPpyz2LOJf9J/d6r3UJXtf5wSIIJG
rUcwO4axAgMBAAECggEAE/XYBE6PTLoigvF2g1XCmjaVqcEsTaNm8yb44w3IuYpr
v+f/QZM3TiHingNckXgSBpLP34RMFs7v9lPVeeX+ECKFHw/+/zBhAzJI8UjNU3vZ
556oxRbDiSyvvB6GCTDMHW6xFYRVx9ccmHlH1Tlabhk4oqaZ3rLHNabyYZq++YW7
EH0YtPXsw5l2J0l2TXpoGfm6lRs6GOJBdzGmBs0i+C9q1qcuKeuitMqfgXBA1fJi
6rK1YSzpMBqAbxpJzKwhmrUOTIvRhK893i98SAHK1OQzbvOB4hZxh70nomYVi6zM
RWNtC6y/4jzDh4h+2HDnorJyVEB7Tha/Uu4KKedukQKBgQDqrj4eZQmRM7zcXymk
7s13pLi95ZO9wBoZNXYhhl6kfI/wmfGS8jU6eBleAaloB4djW6bq6WM7k2PWMI7j
t3NbFuJEWXtE93wcKD9RQN55sYzPD0i1PXh3rAI1d+GtdGJ6atmphdX4VLlflrNU
sN9ENgnaafso3YEez0tlpYEfjQKBgQDJWfCJ//SHi7LuHC5sGAZuno06ujVNqLZE
Hea2r4oYb20+h6rVGboUYMoURgvrYiKwq0J0qN14MvQuuLFuvonH2VgcMA0Io/RP
fi2rdDHxXh5UPyVSEl9pOWBxuBPdcAbHVU8xuNFzB1uEMoSYEgJGCtrVbKif55JM
G1RCbKcYtQKBgE1HdYMyyFS9UcrLt33teVGVt5Qo3l7UvINinHTrt4y4y/lx6B/4
jFilpczUBUIRgJ7SVoPyuM+seGrW8KbCCUWMopPZV4Ndb8wh4L/T+a7fLbwdj1bH
WD0oMk4DHRiuQ6OGPgjZ3pz44VY93O3dlJf0p4f58FADqPpJTs25E20dAoGBAIjE
kuLp/Utk1PFwKwg5eYUCJaRSf4p0ovm55dEJg5/9cBMdTCjcBM16wUjsG4STcETY
z5c2bNkMo1hpE/zJaAVb2MGs0e2gkH6+kn73ukTdTXSkP9FzsWNkGeKkyrmLMs+L
XvPDOmIMCVnOhspU0T6KeQKngBK91V3k4mMMMqRRAoGBANWDs4VQiBjr4DCFjEPG
cmzEhKaQW43zu60eDyIFaF7C5vL9N8nDbxIVFm9aTnKusw9ftW9SEvYiLObBE3Ki
O4e12J2HJBLNAV/H7fPYvjC+s7jT1CisSP6SGzk5kWcEFwq+giQ48tSQE8DfnH90
JKrjuH/tyRxFwwdwBz4Phe6v
-----END PRIVATE KEY-----
''';

const _leaf1Pem = '''
-----BEGIN CERTIFICATE-----
MIIDJDCCAgygAwIBAgICA+kwDQYJKoZIhvcNAQELBQAwGzEZMBcGA1UEAwwQRE1Y
IFRlc3QgUm9vdCBDQTAgFw0yNjExMjQxNjE3MDBaGA8yMTI2MTAzMTE2MTcwMFow
FDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIB
CgKCAQEAuJVB21IFGoeThuqhyQgNlMJVn13P6gbib4sb7HIjl6W9i+SpQSVYqDqw
op9ktA64P3YZuygeKoRhbpBEHgjifhaodcy1Ti6/8IOipNqQI5ZIlko1qz1lCEez
KRShrIPSa/aN+Ag15qyb479skPdarwl0WItzmk1xeetEU9hJRB99RzjHdj7tM/nX
lc7SiFo5STo3JW5+LK7IhGvOp4UtGAAJ5D1TUOKm0iU8dbg5vKVOHXBB6RoHN92V
WcNDNz3XgkJJxATbFLrRD7MLpMaKuqxp96lV75azIqyAOy7d7dn+PpPLbT6cs9iz
iX/Sf3eq91CV7X+cEiCCRq1HMDuGsQIDAQABo3cwdTAJBgNVHRMEAjAAMCgGA1Ud
EQQhMB+CCWxvY2FsaG9zdIcEfwAAAYIMYmFja2VuZC50ZXN0MB0GA1UdDgQWBBQx
svjme/MlrSfV5BEJSvX3YpeW6TAfBgNVHSMEGDAWgBSiwZyj0XBdz2LLB/PT9e9E
Sn09HDANBgkqhkiG9w0BAQsFAAOCAQEAV8ani5N60LULXrjDqLtiIAAXkr9udvo5
AW+jrU6wg0QQn7hMJiM+znLZc5DHoe4aeLgevMshuASiladO9V/DWLvWgujS2+/P
wqvIcdwvst8eskLzu9z+Y+42+qP2KRobhwCg3YoB5cxthKQ2YX7xLrWxDV+hBb5s
yWi25KPk1tgTqhO1pjN7c1UgaPKcbO8PxaqSEb97y2pJlzl8m0QSkOz18eZZWYi2
eZUa/vb5RnVu0Pp4Lvfj4fT7lE0VL1hNkHxXpdty0wKVbLWq8P7yS5gEcWtn4uD2
s2G057ZizH4H3+/+WLNHy76ZmKKFG4w64PjSGy8yVys+JOO7FyBe2g==
-----END CERTIFICATE-----
''';

const _leaf2Pem = '''
-----BEGIN CERTIFICATE-----
MIIDJDCCAgygAwIBAgICB9IwDQYJKoZIhvcNAQELBQAwGzEZMBcGA1UEAwwQRE1Y
IFRlc3QgUm9vdCBDQTAgFw0yNjExMjQxNjE3MDBaGA8yMDc2MTExMTE2MTcwMFow
FDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIB
CgKCAQEAuJVB21IFGoeThuqhyQgNlMJVn13P6gbib4sb7HIjl6W9i+SpQSVYqDqw
op9ktA64P3YZuygeKoRhbpBEHgjifhaodcy1Ti6/8IOipNqQI5ZIlko1qz1lCEez
KRShrIPSa/aN+Ag15qyb479skPdarwl0WItzmk1xeetEU9hJRB99RzjHdj7tM/nX
lc7SiFo5STo3JW5+LK7IhGvOp4UtGAAJ5D1TUOKm0iU8dbg5vKVOHXBB6RoHN92V
WcNDNz3XgkJJxATbFLrRD7MLpMaKuqxp96lV75azIqyAOy7d7dn+PpPLbT6cs9iz
iX/Sf3eq91CV7X+cEiCCRq1HMDuGsQIDAQABo3cwdTAJBgNVHRMEAjAAMCgGA1Ud
EQQhMB+CCWxvY2FsaG9zdIcEfwAAAYIMYmFja2VuZC50ZXN0MB0GA1UdDgQWBBQx
svjme/MlrSfV5BEJSvX3YpeW6TAfBgNVHSMEGDAWgBSiwZyj0XBdz2LLB/PT9e9E
Sn09HDANBgkqhkiG9w0BAQsFAAOCAQEAYjZVqI20ampYGKqHq9L0IOHX1G1oc8+y
tl+he7IqatzWnnTC5L9lG3LPg2hyia/S3CZw3hXom/CGcPkN14bnt+RUniN+2azZ
A1p98i+Tev1wQ1dgR5qRjI01Ax2/RFo0SHpHfUVAVQwQOFkWFLH78U577inoZbqN
+KsS68nq2LoVQE+qVW0ySVIXjOIQnIbrFwX3AfEzP01FxJHXpdDS68yq9vdDCRsl
H7B4SXWI+jHyPWbNtONwXU6JNpb3DhBqJX4F0e4+KKKhn4zvRD/bIAurdEsntnX+
34nGbjFAxVGg8JB1O7a+XuQmGxW45VbYnTo6aHI7M/LH8NcmxWYBqA==
-----END CERTIFICATE-----
''';

const _leaf3KeyPem = '''
-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDB9cAyPy9/yzMg
ZwXBZwiT0iag/MRdlYP0VaY9LNwhb8ry1bzvVzd1tPEZTx+/bGZ+nMatRccP4Wn3
YwvQs7G3a5B/5Zny5dBOb+LDwKh0G1vsZWGaL0QOx42qPEfQqinqD21mCkAX9PQs
JfzwXkwKckhDiAwTakje3XlFqBa99F1HRxXUWDWmKwBRCc3riXoVck2JVSxOQB0u
97gKk9ZiH9Py7YpSIDVNZqipuI1/tuznPYGiMf4xTZtXDsXXw733mkMWBS3xDGkz
HzIAFNBD6O3IBVjPqPGABSgSGPetKUQmremO9kXPxj95pnJNa2DsyfAgPrutemaV
EHl7joRNAgMBAAECggEAIiTBeGbslOW/oorYNcdOOH1kTO8qHyJImAyyxq6csqsk
EhLjn0teaTNYxOCLoW4y7cNp6wsvQ2GmPoUaSZs0Y+pExer0apCflos2I0kJLmU5
jZf8MkDzTVm+G7NgXgByf/BGzRFtXnpBuHrYd7TV1HnxNCghHhLV8JuSs1snY7kv
wMSORIzGMKvZK9QqtdUQvNo1gUbnUwTi/O8DbmbqeHKVr7a3nNNvwbIKXZv5g8r1
vJwVUfEthEA6Koj45/27peVCYteBPZWosF5YrzBtXrgn9cxoMP0o7HSbwfeghXC+
HeSLMBTgpOTL5q99LWq6YLPGjzbvlpCRgrFO4HHpCQKBgQDvkg7xS3BugvsZEAxa
vs+lF9ZzkcOQxh/nAVWk6CviE2e0UfKIMakMFvSTDf87Jkl0R7iqet80YPrAlOx9
w5oKfG4518suMacUEVo/5gav+UG0ZBxzjAxHuCV+P6G6sGRfivKPOe0L8U5K4DzT
5NoqhY0DZPrDDHT73h4iyN+bNQKBgQDPQvH9BfHiuITmYQTwKkuoRMSDHD7JbYbH
bTZ9XuY3z/gOLk972U/xptHxlF8ZoDg+C66rieb++K0dMHK+X84s713B7vMmc1NJ
OfSheUlVS2x6Uxv+ZBiHjNkB16wAKzOH5ra1M+vvk5nZgXdsieM26knZobgsXWem
buCvXQpPuQKBgAlGJS/wFK0igufoeCH3KwCgGJwms2RiVw/RPGiC2FgLGkOfvHzL
N1kRdmxO6Wd3xvYqZJqs4QEdE/fqi/EeZlMrl/TDRslGAMrFFTJODEo5ovKBwZwz
erI4DbOCcRdSBsCwF022F1gUAkzhu1kUjeGBhADyosZ0L/8kDRSZpBZVAoGAL0RT
L6MFcPEnzepeV+8tZeiY8FWmtAU4cY6kmJ7l3eCd7438LoB2zOOAiZmOvqddbDj5
0sEWXxuTT07XPDdZK8JDHZFC/ofafJ6s/Y5NfRhAWv1NKwzk0zT54IOxBDDWBa5G
CLkYm4CL26C8/ZHMsZ9ozCsnd2at1rT+pL+RNHECgYEAjaK8aXnpNPl0n9ATG2IZ
5936gmCUAbEUOxkFVfKoHoUVYYcztd3B7d2vb9y326nKKaQiEye/D1OF6t8og9dC
oQkXxf8/R7fydN2kYGuCuK3EkngEUneyRujB/EUYpcqJw3f4kJT6bNvsta9UHD6N
HeN/FCRyWhif4GLTN/GnVfg=
-----END PRIVATE KEY-----
''';

const _leaf3Pem = '''
-----BEGIN CERTIFICATE-----
MIIDJDCCAgygAwIBAgICC7swDQYJKoZIhvcNAQELBQAwGzEZMBcGA1UEAwwQRE1Y
IFRlc3QgUm9vdCBDQTAgFw0yNjExMjQxNjE3MDFaGA8yMTI2MTAzMTE2MTcwMVow
FDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIB
CgKCAQEAwfXAMj8vf8szIGcFwWcIk9ImoPzEXZWD9FWmPSzcIW/K8tW871c3dbTx
GU8fv2xmfpzGrUXHD+Fp92ML0LOxt2uQf+WZ8uXQTm/iw8CodBtb7GVhmi9EDseN
qjxH0Kop6g9tZgpAF/T0LCX88F5MCnJIQ4gME2pI3t15RagWvfRdR0cV1Fg1pisA
UQnN64l6FXJNiVUsTkAdLve4CpPWYh/T8u2KUiA1TWaoqbiNf7bs5z2BojH+MU2b
Vw7F18O995pDFgUt8QxpMx8yABTQQ+jtyAVYz6jxgAUoEhj3rSlEJq3pjvZFz8Y/
eaZyTWtg7MnwID67rXpmlRB5e46ETQIDAQABo3cwdTAJBgNVHRMEAjAAMCgGA1Ud
EQQhMB+CCWxvY2FsaG9zdIcEfwAAAYIMYmFja2VuZC50ZXN0MB0GA1UdDgQWBBTw
+Sr8PGZg3K6aDkRgwGyD/uCPvDAfBgNVHSMEGDAWgBSiwZyj0XBdz2LLB/PT9e9E
Sn09HDANBgkqhkiG9w0BAQsFAAOCAQEAYbI12ooT4WTsxnc3wxQBxmr2VRd2fFym
+OH1uAgi7GRCzeOntHiVunFyMcPALSImHEENCO4i5vTPtGnSE5hlKzbSDgdO3bm7
R3gexkUVHVoXReNVEcDFxH5FH7KtfIeEE3mz4QSqQLnrQF6IOjfvSKJr8spQwWtW
IlUYFWytTC3rQLHQRDzL3j5ndiRoV+7cLrQBq1UsgvzuvPCh/6yYT1sJI1ck07n9
BMomlMUO2ZYLX1k5OqP33Cf32gV/lKDaumudZ161Te8SdUZHBFe/lsscx4eONonv
qpXd5ayWCSRnRbXZrvsb4tyCOZli/8owSwG6jIcuu2AGXt8jPYJz5Q==
-----END CERTIFICATE-----
''';

const _selfPem = '''
-----BEGIN CERTIFICATE-----
MIIDOzCCAiOgAwIBAgIUA7k6g4oN8CjFk35UlLBWPIMnYb0wDQYJKoZIhvcNAQEL
BQAwFzEVMBMGA1UEAwwMYmFja2VuZC50ZXN0MCAXDTI2MTEyNDE2MTcwMVoYDzIx
MjYxMDMxMTYxNzAxWjAXMRUwEwYDVQQDDAxiYWNrZW5kLnRlc3QwggEiMA0GCSqG
SIb3DQEBAQUAA4IBDwAwggEKAoIBAQC4lUHbUgUah5OG6qHJCA2UwlWfXc/qBuJv
ixvsciOXpb2L5KlBJVioOrCin2S0Drg/dhm7KB4qhGFukEQeCOJ+Fqh1zLVOLr/w
g6Kk2pAjlkiWSjWrPWUIR7MpFKGsg9Jr9o34CDXmrJvjv2yQ91qvCXRYi3OaTXF5
60RT2ElEH31HOMd2Pu0z+deVztKIWjlJOjclbn4srsiEa86nhS0YAAnkPVNQ4qbS
JTx1uDm8pU4dcEHpGgc33ZVZw0M3PdeCQknEBNsUutEPswukxoq6rGn3qVXvlrMi
rIA7Lt3t2f4+k8ttPpyz2LOJf9J/d6r3UJXtf5wSIIJGrUcwO4axAgMBAAGjfTB7
MB0GA1UdDgQWBBQxsvjme/MlrSfV5BEJSvX3YpeW6TAfBgNVHSMEGDAWgBQxsvjm
e/MlrSfV5BEJSvX3YpeW6TAPBgNVHRMBAf8EBTADAQH/MCgGA1UdEQQhMB+CCWxv
Y2FsaG9zdIcEfwAAAYIMYmFja2VuZC50ZXN0MA0GCSqGSIb3DQEBCwUAA4IBAQB3
qhcDWdjt9PzqmYghzboVUR/k4Knmfft92oHbFv/dzETd37ILHa2P7Gp3keVyou2B
oRCpOBUUN/rQmJxb6zqtVNnsdQy91WhXRfcTiCM/xQdeb60QJDSMpn0BCQUNEeIH
Oa7fSoBGXjuGglpTfiq6VYHyIWAcBEKPTT1FqnuBMGYshUTA89o0z/YtE/2D8dvM
SqOqutqwDvgJYf5gYaGh9Ytylgg9wiet9CC8oeMJNN8DhVeAIdz7+NtxHV/uACvy
WV+BK2od4WApRF05sCyfIKBUCek9WHpgnP14gz0LVaZryVRL+a8XFq1n46MbQIfv
fobUQWZUXqGWEGX8Y4lS
-----END CERTIFICATE-----
''';

const _pinnedSpki1 =
    '989c5c086f8d5b41e27007f3c5405d0ebf31126fd396426f9503645b6c9e8292';
const _wrongSpki3 =
    '8804b60a8b568f566ade7060ab68485967fb64a5199c26b4820a806149c1b58b';

Uint8List _pemToDer(String pem) {
  final body = pem
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && !l.startsWith('-----'))
      .join();
  return Uint8List.fromList(base64Decode(body));
}

Future<HttpServer> _startTlsServer({
  required String certPem,
  required String keyPem,
  required List<String> receivedPaths,
}) async {
  final ctx = SecurityContext()
    ..useCertificateChainBytes(utf8.encode(certPem))
    ..usePrivateKeyBytes(utf8.encode(keyPem));
  final server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    ctx,
  );
  server.listen((req) async {
    receivedPaths.add(req.uri.path);
    req.response.statusCode = 200;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode({'status': 'ok'}));
    await req.response.close();
  });
  return server;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    HttpOverrides.global = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      _secureStorageChannel,
      (call) async => null,
    );
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsProvider.instance.load();
    await XdmBackendClient.setApiKey('test-secret-token');
    XdmBackendClient().resetTlsForTesting();
  });

  tearDown(() async {
    XdmBackendClient().resetTlsForTesting();
    await SettingsProvider.instance.setBackendUrl('');
  });

  test(
      'SPKI extractor computes identical SPKI SHA-256 across rotating leaf certs',
      () {
    final der1 = _pemToDer(_leaf1Pem);
    final der2 = _pemToDer(_leaf2Pem);
    final der3 = _pemToDer(_leaf3Pem);

    // Whole-cert DER hashes differ on rotated cert, while SPKI hashes match.
    expect(sha256.convert(der1).toString(),
        isNot(sha256.convert(der2).toString()));
    expect(TlsSpkiPinning.spkiSha256Hex(der1), equals(_pinnedSpki1));
    expect(TlsSpkiPinning.spkiSha256Hex(der2), equals(_pinnedSpki1));
    expect(TlsSpkiPinning.spkiSha256Hex(der3), equals(_wrongSpki3));
  });

  test(
      'FIX-0.1 & P0 #8: dead validateCertificate removed and badCertificateCallback rejects self-signed cert',
      () async {
    final received = <String>[];
    final selfServer = await _startTlsServer(
      certPem: _selfPem,
      keyPem: _leaf1KeyPem,
      receivedPaths: received,
    );
    addTearDown(() => selfServer.close(force: true));

    await SettingsProvider.instance
        .setBackendUrl('https://127.0.0.1:${selfServer.port}');
    XdmBackendClient().configureTlsForTesting(
      spkiPinsByHost: {
        '127.0.0.1': {_pinnedSpki1}
      },
    );

    final adapter = XdmBackendClient().debugDioForTesting.httpClientAdapter
        as IOHttpClientAdapter;
    expect(adapter.validateCertificate, isNull,
        reason: 'Dead validateCertificate callback must be removed');

    await expectLater(
      XdmBackendClient().health(),
      throwsA(isA<BackendNetworkException>()),
    );
    expect(received, isEmpty,
        reason:
            'Self-signed TLS cert must be rejected before sending HTTP headers');
  });

  test('P0 #8: rotating leaf cert fixture succeeds when SPKI matches pin',
      () async {
    final caContext = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificatesBytes(utf8.encode(_caPem));

    final received1 = <String>[];
    final server1 = await _startTlsServer(
      certPem: _leaf1Pem,
      keyPem: _leaf1KeyPem,
      receivedPaths: received1,
    );
    addTearDown(() => server1.close(force: true));

    final received2 = <String>[];
    final server2 = await _startTlsServer(
      certPem: _leaf2Pem,
      keyPem: _leaf1KeyPem,
      receivedPaths: received2,
    );
    addTearDown(() => server2.close(force: true));

    XdmBackendClient().configureTlsForTesting(
      spkiPinsByHost: {
        '127.0.0.1': {_pinnedSpki1}
      },
      securityContext: caContext,
    );

    await SettingsProvider.instance
        .setBackendUrl('https://127.0.0.1:${server1.port}');
    XdmBackendClient().refreshConfig();
    final res1 = await XdmBackendClient().health();
    expect(res1['status'], equals('ok'));
    expect(received1, equals(['/health']));

    // Rotate to leaf2 (new serial/validity/cert.der, same SPKI): must succeed!
    await SettingsProvider.instance
        .setBackendUrl('https://127.0.0.1:${server2.port}');
    XdmBackendClient().refreshConfig();
    final res2 = await XdmBackendClient().health();
    expect(res2['status'], equals('ok'));
    expect(received2, equals(['/health']));
  });

  test(
      'P0 #8: wrong-SPKI fixture (signed by trusted CA) is rejected BEFORE sending HTTP headers',
      () async {
    final caContext = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificatesBytes(utf8.encode(_caPem));

    final receivedWrong = <String>[];
    final wrongServer = await _startTlsServer(
      certPem: _leaf3Pem,
      keyPem: _leaf3KeyPem,
      receivedPaths: receivedWrong,
    );
    addTearDown(() => wrongServer.close(force: true));

    await SettingsProvider.instance
        .setBackendUrl('https://127.0.0.1:${wrongServer.port}');
    XdmBackendClient().configureTlsForTesting(
      spkiPinsByHost: {
        '127.0.0.1': {_pinnedSpki1}
      },
      securityContext: caContext,
    );

    await expectLater(
      XdmBackendClient().health(),
      throwsA(isA<BackendNetworkException>()),
    );
    expect(receivedWrong, isEmpty,
        reason:
            'Wrong-SPKI cert must abort TLS before writing Authorization headers');
  });

  test(
      'P0 #8: TLS-only mode (no SPKI pins) validates via CA and still rejects untrusted certs',
      () async {
    final caContext = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificatesBytes(utf8.encode(_caPem));

    final receivedOk = <String>[];
    final caServer = await _startTlsServer(
      certPem: _leaf3Pem,
      keyPem: _leaf3KeyPem,
      receivedPaths: receivedOk,
    );
    addTearDown(() => caServer.close(force: true));

    final receivedSelf = <String>[];
    final selfServer = await _startTlsServer(
      certPem: _selfPem,
      keyPem: _leaf1KeyPem,
      receivedPaths: receivedSelf,
    );
    addTearDown(() => selfServer.close(force: true));

    XdmBackendClient().configureTlsForTesting(
      spkiPinsByHost: const {},
      securityContext: caContext,
    );

    await SettingsProvider.instance
        .setBackendUrl('https://127.0.0.1:${caServer.port}');
    XdmBackendClient().refreshConfig();
    expect((await XdmBackendClient().health())['status'], equals('ok'));
    expect(receivedOk, equals(['/health']));

    await SettingsProvider.instance
        .setBackendUrl('https://127.0.0.1:${selfServer.port}');
    XdmBackendClient().refreshConfig();
    await expectLater(
      XdmBackendClient().health(),
      throwsA(isA<BackendNetworkException>()),
    );
    expect(receivedSelf, isEmpty);
  });
}
