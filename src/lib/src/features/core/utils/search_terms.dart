import 'package:yayma/src/rust/api/content.dart' as rust;
import 'package:yayma/src/rust/frb_generated.dart';

List<String> searchTerms(String query) {
  if (query.trim().isEmpty || !RustLib.instance.initialized) {
    return [query.trim().toLowerCase()];
  }
  return rust.searchVariants(query: query);
}
