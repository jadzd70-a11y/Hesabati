/// معادلة الربح الصافي المعتمدة:
/// الربح الصافي = (مجموع لاكيس اليوم + مجموع الكاش اليوم + أجرة العامل + مصاريف المحل + مشتريات السلع) − مجموع لاكيس البارحة
class ProfitCalculator {
  static double netProfit({
    required num lacisToday,
    required num worker,
    required num expensesTotal,
    required num goodsTotal,
    num dailyProfit = 0,
    num? cashToday,
    required num prevLacis,
  }) {
    final effectiveCashToday = cashToday ?? dailyProfit;
    return ((lacisToday + effectiveCashToday + worker + expensesTotal + goodsTotal) - prevLacis).toDouble();
  }
}
