/// معادلة الربح الصافي المتفق عليها — حرفياً، لا تتغير:
/// الربح الصافي = (لاكيس اليوم + العامل + المصروفات + السلع + الربح اليومي) − لاكيس البارحة
class ProfitCalculator {
  static double netProfit({
    required num lacisToday,
    required num worker,
    required num expensesTotal,
    required num goodsTotal,
    required num dailyProfit,
    required num prevLacis,
  }) {
    return ((lacisToday + worker + expensesTotal + goodsTotal + dailyProfit) - prevLacis).toDouble();
  }
}
