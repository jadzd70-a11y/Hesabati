/// ماركات السيارات والدراجات المعروفة — قائمة بيانات فقط (قابلة للتوسيع من التطبيق).
///
/// لا تُستخدم للربط: ربط المخزون يبقى بمعرّف المنتج (UUID). الماركة مجرد وصف
/// لتصنيف منتج الكاج أو لاختيار الشعار المقترح داخل عملية الترقيم.
library;

class VehicleBrands {
  const VehicleBrands._();

  static const List<String> cars = <String>[
    'Dacia', 'Renault', 'Peugeot', 'Citroën', 'Volkswagen', 'Mercedes',
    'BMW', 'Audi', 'Toyota', 'Hyundai', 'Kia', 'Ford', 'Fiat', 'Skoda',
    'Seat', 'Nissan', 'Honda', 'Mazda', 'Suzuki', 'Chevrolet', 'Opel',
    'Mitsubishi', 'Chery', 'BYD', 'Geely', 'MG', 'Land Rover', 'Volvo',
    'Porsche', 'Jeep', 'Lada', 'SsangYong', 'Cupra', 'Mini', 'Alfa Romeo',
    'Abarth', 'Acura', 'Aixam', 'Alpine', 'Aston Martin', 'Bentley',
    'Bolloré', 'Bugatti', 'Buick', 'Cadillac', 'Changan', 'CheryExeed',
    'Chrysler', 'Corvette', 'Daihatsu', 'Dodge', 'DS', 'Dongfeng', 'Ferrari',
    'Fisker', 'GAC', 'Genesis', 'GMC', 'Great Wall', 'Haval', 'Hummer',
    'Infiniti', 'Isuzu', 'Iveco', 'Jaguar', 'Jetour', 'Karry', 'Koenigsegg',
    'Lamborghini', 'Lancia', 'Lexus', 'Lincoln', 'Lotus', 'Lynk & Co',
    'Mahindra', 'Maserati', 'Maxus', 'Maybach', 'McLaren', 'Mercury',
    'Mobilize', 'Nio', 'Omoda', 'Ora', 'Pagani', 'Perodua', 'Polestar',
    'Pontiac', 'Proton', 'RAM', 'Rover', 'Saab', 'Saturn', 'Scion',
    'Seres', 'Smart', 'Subaru', 'Tata', 'Tesla', 'Think', 'Tofaş',
    'Troller', 'Vauxhall', 'VinFast', 'Wuling', 'Xpeng', 'Zastava', 'Zotye',
    'Baojun', 'Bestune', 'Borgward', 'Brilliance', 'Caterham', 'Cobalt',
    'Datsun', 'Denza', 'DeSoto', 'Eagle', 'FAW', 'Foton', 'Hino', 'Holden',
    'Hongqi', 'Hozon', 'IVECO', 'JAC', 'Kaiyi', 'Karsan', 'LDV', 'Leapmotor',
    'Lifan', 'Ligier', 'Lucid', 'MAN', 'Maruti', 'Microcar', 'Nissan Diesel',
    'Oldsmobile', 'Plymouth', 'Qoros', 'Rivian', 'Rolls-Royce', 'Ruf',
    'Scania', 'SEAT Cupra', 'Singer', 'Soueast', 'Spartan', 'Trabant',
    'UAZ', 'Venturi', 'Wiesmann', 'Zhidou', 'Zimmer',
  ];

  static const List<String> motorcycles = <String>[
    'Honda', 'Yamaha', 'Suzuki', 'Kawasaki', 'BMW', 'KTM', 'Ducati',
    'Harley-Davidson', 'Triumph', 'Aprilia', 'Benelli', 'Sym', 'Kymco',
    'Vespa', 'Piaggio', 'Lifan', 'Zontes', 'CFMoto', 'Keeway', 'TVS',
    'Bajaj', 'Hero', 'Royal Enfield', 'Husqvarna', 'Moto Guzzi', 'MV Agusta',
    'Norton', 'Peugeot', 'QJ Motor', 'Rieju', 'Sherco', 'Sinnis', 'Taro',
    'Ural', 'Voge', 'Zero', 'Zontes', 'Bultaco', 'Derbi', 'GasGas',
  ];

  static List<String> forVehicle(String vehicle) =>
      vehicle == 'motorcycle' ? motorcycles : cars;
}
