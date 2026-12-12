import 'package:arunstore/theme/theme_colors.dart';
import 'package:arunstore/l10n/app_localization.dart';
import 'package:arunstore/model/categoriesmodel.dart';
import 'package:arunstore/widgets/product_image.dart';
import 'package:flutter/material.dart';

class orderscreen extends StatelessWidget {
  final Product product;
  final int quantity;


  const orderscreen({
    super.key,
    required this.product,
    required this.quantity,
    
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: context.appSurface(Colors.white),
        borderRadius: BorderRadius.circular(10),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withOpacity(0.12),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          /// Image
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: ProductImage(
              imageUrl: product.imageUrl,
              width: 145,
              height: 145,
              fit: BoxFit.cover,
            ),
          ),

          const SizedBox(width: 8),

          /// Name & Price
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppDataText(
                  product.name, fallback: 'Unnamed',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                AppText(
                  '₹${product.price ?? 0}',
                  style:  TextStyle(
                    fontSize: 13,
                    color: context.appForeground(Colors.green),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                AppText('Quantity: $quantity'),
              ],
            ),
          ),

          /// Quantity
        
        ],
      ),
    );
  }

 
}
