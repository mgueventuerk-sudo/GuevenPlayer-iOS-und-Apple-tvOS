import Foundation

/// Browser-Gegenstück zu `ShareKey`: ChaCha20-Poly1305 in JavaScript (ohne HTTPS gibt es im Browser kein WebCrypto).
/// shareKey() liest den Schlüssel aus #k=…, seal(key, text) liefert {n, c} für `ShareKey.open`.
/// Unverändert aus core/security/SealScript.kt übernommen (dort gegen RFC 8439 geprüft).
enum SealScript {
    static let js = #"""
function rd(b,i){return (b[i]|b[i+1]<<8|b[i+2]<<16|b[i+3]<<24)>>>0;}
function rl(a,n){return ((a<<n)|(a>>>(32-n)))>>>0;}
function q(x,a,b,c,d){x[a]=x[a]+x[b];x[d]=rl(x[d]^x[a],16);x[c]=x[c]+x[d];x[b]=rl(x[b]^x[c],12);
  x[a]=x[a]+x[b];x[d]=rl(x[d]^x[a],8);x[c]=x[c]+x[d];x[b]=rl(x[b]^x[c],7);}
function chacha(key,nonce,data,ctr){
  var out=new Uint8Array(data.length),st=new Uint32Array(16),w=new Uint32Array(16),i;
  for(var p=0;p<data.length;p+=64){
    st[0]=0x61707865;st[1]=0x3320646e;st[2]=0x79622d32;st[3]=0x6b206574;
    for(i=0;i<8;i++)st[4+i]=rd(key,i*4);
    st[12]=ctr++;st[13]=rd(nonce,0);st[14]=rd(nonce,4);st[15]=rd(nonce,8);
    w.set(st);
    for(i=0;i<10;i++){q(w,0,4,8,12);q(w,1,5,9,13);q(w,2,6,10,14);q(w,3,7,11,15);
      q(w,0,5,10,15);q(w,1,6,11,12);q(w,2,7,8,13);q(w,3,4,9,14);}
    for(i=0;i<16;i++)w[i]=w[i]+st[i];
    for(i=0;i<64&&p+i<data.length;i++)out[p+i]=data[p+i]^((w[i>>2]>>>((i&3)*8))&255);
  }
  return out;
}
function le(b){var x=BigInt(0);for(var i=b.length-1;i>=0;i--)x=(x<<BigInt(8))|BigInt(b[i]);return x;}
function poly(k,m){
  var r=le(k.subarray(0,16))&BigInt('0x0ffffffc0ffffffc0ffffffc0fffffff'),s=le(k.subarray(16,32));
  var p=(BigInt(1)<<BigInt(130))-BigInt(5),a=BigInt(0);
  for(var i=0;i<m.length;i+=16){var b=m.subarray(i,i+16);a=(a+le(b)+(BigInt(1)<<BigInt(8*b.length)))*r%p;}
  a=(a+s)&((BigInt(1)<<BigInt(128))-BigInt(1));
  var t=new Uint8Array(16);for(var j=0;j<16;j++){t[j]=Number(a&BigInt(255));a=a>>BigInt(8);}
  return t;
}
function b64(a){var s='';for(var i=0;i<a.length;i++)s+=String.fromCharCode(a[i]);return btoa(s);}
function unb64(s){s=s.replace(/-/g,'+').replace(/_/g,'/');while(s.length%4)s+='=';
  var b=atob(s),a=new Uint8Array(b.length);for(var i=0;i<b.length;i++)a[i]=b.charCodeAt(i);return a;}
function shareKey(){var m=/[#&]k=([A-Za-z0-9_-]+)/.exec(location.hash);var k=m?unb64(m[1]):null;return k&&k.length===32?k:null;}
function seal(key,text){
  var nonce=crypto.getRandomValues(new Uint8Array(12));
  var c=chacha(key,nonce,new TextEncoder().encode(text),1);
  var pad=(16-c.length%16)%16,m=new Uint8Array(c.length+pad+16),len=c.length;
  m.set(c,0);
  for(var i=0;i<8;i++){m[c.length+pad+8+i]=len%256;len=Math.floor(len/256);}
  var out=new Uint8Array(c.length+16);
  out.set(c,0);out.set(poly(chacha(key,nonce,new Uint8Array(32),0),m),c.length);
  return {n:b64(nonce),c:b64(out)};
}
"""#
}

/// HTML-Seiten, die das Smartphone nach dem Scannen des QR-Codes angezeigt bekommt (Port von SetupPage.kt).
enum SetupPage {
    private static let style = """
        *{box-sizing:border-box}body{margin:0;font-family:system-ui,-apple-system,sans-serif;background:#07090f;color:#f4f5fa}
        main{max-width:480px;margin:0 auto;padding:24px 16px 48px}h1{font-size:22px;margin:8px 0 4px}
        p{color:#a2a8b8;line-height:1.5}label{display:block;font-size:14px;margin:16px 0 6px;color:#c9cdd8}
        input{width:100%;padding:14px;border-radius:10px;border:1px solid #262b3b;background:#10131c;color:#fff;font-size:16px}
        .tabs{display:flex;gap:8px;margin:20px 0 4px}.tabs label{flex:1;margin:0;text-align:center;padding:12px;border-radius:10px;
        border:1px solid #262b3b;background:#10131c;cursor:pointer}.tabs input{display:none}
        .tabs input:checked+span{color:#fff}.tabs label:has(input:checked){border-color:#5b5cf6;background:#1d1e4d}
        button{width:100%;margin-top:28px;padding:16px;border:0;border-radius:10px;background:linear-gradient(90deg,#5b5cf6,#22d3ee);color:#fff;font-size:17px;font-weight:600}
        .hide{display:none}.hint{font-size:13px;color:#7c8396;margin-top:6px}
        """

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }

    static func form(token: String) -> String {
        """
        <!doctype html><html lang="de"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>GuevenPlayer einrichten</title>
        <style>\(style)</style></head><body><main>
        <h1>GuevenPlayer einrichten</h1>
        <p>Gib hier deine Zugangsdaten ein. Sie werden im Browser verschlüsselt und direkt an deinen Fernseher im selben WLAN gesendet.</p>
        <form id="f">
          <input type="hidden" name="t" value="\(escape(token))">
          <div class="tabs">
            <label><input type="radio" name="type" value="xtream" checked onchange="sw()"><span>Xtream Codes</span></label>
            <label><input type="radio" name="type" value="m3u" onchange="sw()"><span>M3U-Link</span></label>
          </div>
          <label for="name">Name (optional)</label><input id="name" name="name" placeholder="z. B. Mein IPTV">
          <div id="x">
            <label for="server">Server-URL</label>
            <input id="server" name="server" inputmode="url" autocapitalize="off" autocorrect="off" placeholder="http://anbieter.tv:8080">
            <label for="user">Benutzername</label><input id="user" name="user" autocapitalize="off" autocorrect="off">
            <label for="pass">Passwort</label><input id="pass" name="pass" type="password" autocapitalize="off">
          </div>
          <div id="m" class="hide">
            <label for="m3u">M3U-URL</label>
            <input id="m3u" name="m3u" inputmode="url" autocapitalize="off" autocorrect="off" placeholder="http://…/get.php?…">
            <div class="hint">Tipp: get.php-Links werden automatisch als Xtream-Zugang erkannt (mit Covern &amp; Beschreibungen).</div>
          </div>
          <label for="epg">EPG-URL (optional)</label>
          <input id="epg" name="epg" inputmode="url" autocapitalize="off" autocorrect="off" placeholder="http://…/epg.xml.gz">
          <button type="submit">An Fernseher senden</button>
          <div id="status"></div>
        </form></main>
        <script>\(SealScript.js)
        var key=shareKey(),st=document.getElementById('status');
        if(!key){st.textContent='Bitte den QR-Code am Fernseher scannen – dieser Link ist unvollständig.';}
        document.getElementById('f').onsubmit=function(e){
          e.preventDefault();
          if(!key){return;}
          st.textContent='Wird verschlüsselt gesendet…';
          fetch('/submit?t=\(escape(token))',{method:'POST',headers:{'Content-Type':'application/json'},
            body:JSON.stringify(seal(key,new URLSearchParams(new FormData(this)).toString()))})
            .then(function(r){return r.text();})
            .then(function(html){document.open();document.write(html);document.close();})
            .catch(function(){st.textContent='Senden fehlgeschlagen. Sind Handy und Fernseher im selben WLAN?';});
        };
        function sw(){var m=document.querySelector('input[name=type]:checked').value==='m3u';
        document.getElementById('x').className=m?'hide':'';document.getElementById('m').className=m?'':'hide';}</script>
        </body></html>
        """
    }

    static func message(_ title: String, _ text: String) -> String {
        """
        <!doctype html><html lang="de"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>\(escape(title))</title>
        <style>\(style)</style></head><body><main><h1>\(escape(title))</h1><p>\(escape(text))</p></main></body></html>
        """
    }
}
