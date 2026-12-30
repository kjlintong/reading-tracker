import 'package:csv/csv.dart';

/// CSV 文本归一化：让 Windows / Excel 导出的文件也能正确解析。
///
/// 桌面端导入的 CSV 大多来自 Excel / Notion / Goodreads 在 Windows 上
/// 导出，两个老坑：
/// - **CRLF 换行**：解析器写死 `eol: '\n'` 时，每行最后一列会拖着
///   一个 `\r`（书名、状态、评分全被污染，还很难察觉）；
/// - **UTF-8 BOM**：Excel 导出的 CSV 常带 BOM，第一个表头会变成
///   `\uFEFFtitle`，列名匹配直接失败、整表导不进来。
///
/// 归一化只动行尾与文件头，不碰引号内的内容语义：引号字段里真正的
/// `\r\n` 是字段内容的一部分——但 csv 包在 eol='\n' 下本来就会把
/// 引号内的 `\r` 留在字段里，归一化前后行为一致，不引入新差异。
String normalizeCsvText(String content) {
  var s = content;
  if (s.startsWith('\uFEFF')) s = s.substring(1);
  return s.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
}

/// 解析 CSV 文本为行列矩阵（已做 [normalizeCsvText]）。
List<List<dynamic>> parseCsvText(String content) =>
    const CsvToListConverter(eol: '\n').convert(normalizeCsvText(content));
