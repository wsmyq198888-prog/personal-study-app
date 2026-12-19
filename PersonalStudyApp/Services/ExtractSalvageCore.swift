import Foundation

// S17-S19 截断容错核心（批次9）：模型返回 {"questions":[...]} 中途截断时，
// 逐题增量扫描救回已完整的题目/知识条目，禁止整批 parseFailed 静默丢题。
// 纯逻辑无副作用，替代门禁以真实截断形态回放验证。

struct SalvageResult{var rebuiltJSON:String?;var salvagedByKey:[String:Int];var truncated:Bool;var incompleteTail:Bool;var totalSalvaged:Int{salvagedByKey.values.reduce(0,+)}}
enum ExtractSalvageCore{
 static func salvage(from text:String)->SalvageResult{
  let a=Array(stripFences(text))
  var r=SalvageResult(rebuiltJSON:nil,salvagedByKey:[:],truncated:false,incompleteTail:false)
  if a.isEmpty{return r}
  var keptLists:[(String,[String])]=[]
  var seen=Set<String>()
  var i=0
  while i<a.count{
   if a[i]=="\""{
    guard let se=scanString(a,i) else{break}
    let key=String(a[(i+1)..<(se-1)])
    var j=se
    skipWS(a,&j)
    if j<a.count && a[j]==":"{
     j+=1
     skipWS(a,&j)
     if j<a.count && a[j]=="[" && !seen.contains(key){
      seen.insert(key)
      let arrStart=j
      var k=arrStart+1
      var kept:[String]=[]
      var closed=false
      while k<a.count{
       while k<a.count && (isWS(a[k]) || a[k]==","){k+=1}
       if k>=a.count{r.truncated=true;r.incompleteTail=true;break}
       if a[k]=="]"{closed=true;k+=1;break}
       if a[k]=="{"{
        if let e=scanObject(a,k){
         kept.append(String(a[k..<e]))
         k=e
        }else{
         r.truncated=true;r.incompleteTail=true;break
        }
       }else{
        if !skipNonObject(a,&k){
         r.truncated=true;r.incompleteTail=true;break
        }
        if k<a.count && a[k]=="]"{closed=true;k+=1;break}
        if k<a.count && a[k]==","{k+=1;continue}
        if k>=a.count{r.truncated=true;r.incompleteTail=true;break}
       }
      }
      if !kept.isEmpty{
       r.salvagedByKey[key]=kept.count
       keptLists.append((key,kept))
      }
      if closed{
       i=k
       continue
      }else{
       i=a.count
       break
      }
     }
    }
    i=se
   }else{
    i+=1
   }
  }
  if outerNeverBalances(a){r.truncated=true}
  if !keptLists.isEmpty{
   var parts:[String]=[]
   for (key,kept) in keptLists{
    parts.append("\""+key+"\":["+kept.joined(separator:",")+"]")
   }
   r.rebuiltJSON="{"+parts.joined(separator:",")+"}"
  }
  return r
 }
 private static func stripFences(_ s:String)->String{
  if !s.contains("```"){return s}
  var lines:[String]=[]
  for line in s.split(separator:"\n",omittingEmptySubsequences:false){
   let t=String(line).trimmingCharacters(in:.whitespaces)
   if t.hasPrefix("```"){
    let rest=String(t.dropFirst(3))
    if rest.hasPrefix("{") || rest.hasPrefix("["){lines.append(rest)}
   }else if t.hasSuffix("```"){
    lines.append(String(t.dropLast(3)))
   }else{
    lines.append(String(line))
   }
  }
  return lines.joined(separator:"\n").replacingOccurrences(of:"```",with:"")
 }
 private static func isWS(_ c:Character)->Bool{return c==" " || c=="\n" || c=="\t" || c=="\r"}
 private static func skipWS(_ a:[Character],_ i:inout Int){while i<a.count && isWS(a[i]){i+=1}}
 private static func scanString(_ a:[Character],_ start:Int)->Int?{
  if start>=a.count || a[start] != "\""{return nil}
  var i=start+1
  while i<a.count{
   let c=a[i]
   if c == "\\" {i+=2}
   else if c == "\"" {return i+1}
   else{i+=1}
  }
  return nil
 }
 private static func scanObject(_ a:[Character],_ start:Int)->Int?{
  if start>=a.count || a[start] != "{"{return nil}
  var depth=0
  var i=start
  while i<a.count{
   let c=a[i]
   if c == "\""{
    guard let e=scanString(a,i) else{return nil}
    i=e
    continue
   }
   if c == "{" {depth+=1}
   else if c == "}"{
    depth-=1
    if depth==0{return i+1}
   }
   i+=1
  }
  return nil
 }
 private static func skipNonObject(_ a:[Character],_ index:inout Int)->Bool{
  var depth=0
  var i=index
  while i<a.count{
   let c=a[i]
   if c == "\""{
    guard let e=scanString(a,i) else{index=a.count;return false}
    i=e
    continue
   }
   if c == "{" || c == "[" {depth+=1}
   else if c == "]"{
    if depth==0{index=i;return true}
    depth-=1
   }else if c == "}"{
    if depth>0{depth-=1}
   }else if c == "," && depth==0{
    index=i;return true
   }
   i+=1
  }
  index=i
  return false
 }
 private static func outerNeverBalances(_ a:[Character])->Bool{
  var start=0
  while start<a.count && isWS(a[start]){start+=1}
  if start>=a.count || a[start] != "{"{return false}
  var depth=0
  var i=start
  while i<a.count{
   let c=a[i]
   if c == "\""{
    guard let e=scanString(a,i) else{return true}
    i=e
    continue
   }
   if c == "{" {depth+=1}
   else if c == "}"{
    depth-=1
    if depth==0{return false}
   }
   i+=1
  }
  return depth != 0
 }
}

extension ExtractSalvageCore {
    /// 单页分流（S18）：文本够走文本提取，文本弱但有原图走视觉，都没有明示无内容（不静默跳过）
    static func pageRoute(bodyCount: Int, hasImage: Bool) -> String {
        if bodyCount >= 150 { return "text" }
        return hasImage ? "vision" : "none"
    }

    /// 超长单页按段切分（S19 一页切题）：每段 ≤limit 字，优先在换行处断，
    /// 拼接各段与原文逐字相等，不丢字。
    static func segments(body: String, limit: Int) -> [String] {
        let lim = max(100, limit)
        if body.count <= lim { return body.isEmpty ? [] : [body] }
        let chars = Array(body)
        var out: [String] = []
        var start = 0
        while start < chars.count {
            if chars.count - start <= lim {
                out.append(String(chars[start...])); break
            }
            var cut = start + lim
            var probe = cut - 1
            while probe > start + lim * 3 / 5 {
                if chars[probe] == "\n" { cut = probe + 1; break }
                probe -= 1
            }
            out.append(String(chars[start..<cut]))
            start = cut
        }
        return out
    }
}
