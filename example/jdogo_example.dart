import 'package:jdogo/jdogo.dart' as jdogo;

void main() {
  final orders = [
    for (var i = 0; i < 6; i++)
      {'id': 1001 + i, 'customer': 'Customer $i', 'status': i.isEven ? 'shipped' : 'pending', 'total': 20 + 5 * i},
  ];

  final text = jdogo.encode(orders);
  print(text);
  // @id+,customer,status,total
  // 1001,Customer 0,shipped,20
  // 1,Customer 1,pending,25
  // ...

  final back = jdogo.decode(text) as List;
  print(jdogo.jdogoEquals(orders, back)); // true

  print(jdogo.encodeReadable({'name': 'Ana', 'score': 0.5}));
  // @=name,score
  // Ana,0.5
}
